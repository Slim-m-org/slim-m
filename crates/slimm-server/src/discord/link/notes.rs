// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages of Discord that have to be looked at once more: deletes that wait for an
//! administrator or for the copy, and messages that are read again.

use std::time::Duration;

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord_reader::ReadError;

use super::job::Job;
use super::{Trouble, brake, compare, inbound, threads};
use crate::ids::MessageId;
use crate::message_removed::RemovedMessages;
use crate::state::AppState;
use crate::store::discord_link::{Noted, Side};

const LOOK_EVERY: Duration = Duration::from_secs(5);
/// Many votes and reactions of one moment are one question.
const GATHER: Duration = Duration::from_millis(700);

pub(super) async fn run(job: &Job) -> Result<(), Trouble> {
    if !job.is_ending() {
        threads::find_loose(job).await?;
    }
    loop {
        tokio::select! {
            () = job.noted.notified() => {}
            () = tokio::time::sleep(LOOK_EVERY) => {}
        }
        tokio::time::sleep(GATHER).await;
        if !job.is_ending() {
            threads::hang_loose(job).await?;
        }
        let mut after = Snowflake(0);
        loop {
            let notes = job.state.store.notes_from_discord(after).await?;
            let Some(last) = notes.last() else { break };
            after = last.message;
            for note in &notes {
                match one(job, note).await {
                    Ok(true) => job.state.store.settle_from_discord(note).await?,
                    Ok(false) => {}
                    Err(Trouble::There(err @ (ReadError::Ended(_) | ReadError::Token))) => {
                        return Err(err.into());
                    }
                    Err(Trouble::There(err)) => {
                        tracing::warn!(error = %err, "a message could not be read again yet");
                    }
                    Err(here) => return Err(here),
                }
            }
        }
    }
}

/// Whether it is dealt with.
async fn one(job: &Job, note: &Noted) -> Result<bool, Trouble> {
    let store = &job.state.store;
    let Some(channel) = job.channel(note.channel).await? else {
        return Ok(true);
    };
    let id = inbound::local(job, note.message).await?;
    if store.message(id).await?.is_none() {
        // Not here: the copy may still bring it.
        let is_deleted = store.message_including_deleted(id).await?.is_some();
        let is_coming = channel.behind_to.is_some() && note.message > channel.read_to;
        let is_walked = store.is_discord_channel_walked(note.channel).await?;
        // A link that ends does not wait for the copy.
        if is_deleted || job.is_ending() {
            return Ok(true);
        }
        if !is_walked || is_coming {
            return Ok(false);
        }
        if !note.is_gone {
            compare::bring(job, &channel, note.message).await?;
        }
        return Ok(true);
    }
    if !note.is_gone {
        if !job.is_ending() {
            compare::again(job, &channel, note.message).await?;
        }
        return Ok(true);
    }
    if !note.is_free && store.holds_discord_deletes(job.id, Side::Discord).await? {
        return Ok(false);
    }
    inbound::delete(job, (note.channel, note.message), note.is_free).await?;
    Ok(store.message(id).await?.is_none())
}

/// Deletes that were held back when Discord ended the link. Nothing of it runs any more, so
/// they are carried out here alone. `only_free` are those somebody let go already.
pub(super) async fn carry_out(state: &AppState, only_free: bool) -> anyhow::Result<()> {
    let store = &state.store;
    let key = store.discord_key().await?;
    let mut after = Snowflake(0);
    loop {
        let notes = store.notes_from_discord(after).await?;
        let Some(last) = notes.last() else { break };
        after = last.message;
        let due = |note: &&Noted| note.is_gone && (note.is_free || !only_free);
        for note in notes.iter().filter(due) {
            let ours = store.discord_pair_of(note.message).await?;
            let from_there = ours.is_none().then_some(&key);
            let id = ours.map_or_else(
                || MessageId(note.message.imported_uuid(Kind::Message, &key)),
                |pair| pair.message,
            );
            if let Some(message) = store.message(id).await? {
                let at = (message.channel_id, id);
                let outcome = store.delete_from_discord(from_there, at).await?;
                RemovedMessages::one(at, outcome)
                    .announce(store, &state.hub, &state.media)
                    .await;
            }
        }
    }
    match only_free {
        true => Ok(()),
        false => {
            store.settle_held_discord_deletes().await?;
            brake::looked_at(state, Side::Discord).await;
            Ok(())
        }
    }
}
