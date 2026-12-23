// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deleting what is not on Discord any more. A message that is missing between others was
//! deleted there and goes. Where Discord shows nothing at all, or the whole channel is gone,
//! the owner of the Space says whether the copy goes too.

use std::time::Duration;

use super::check::Repairs;
use super::job::Job;
use super::{Imports, Refusal};
use crate::ids::{ChannelId, MessageId};
use crate::state::AppState;
use crate::store::discord_import::{ChannelRow, Going, Gone};

/// So many may go although Discord showed nothing, once it said that the bot may read there.
const FEW: usize = 100;
const TRY_AGAIN_AFTER: Duration = Duration::from_secs(30);

/// Deletes messages of a channel that are not on Discord any more. `is_shown` when Discord
/// answered with any message of the channel, which proves what is missing among them.
pub(super) async fn remove(
    job: &Job,
    channel: &ChannelRow,
    mut gone: Vec<MessageId>,
    is_shown: bool,
) -> anyhow::Result<Repairs> {
    let store = &job.state.store;
    if is_shown {
        store.is_not_gone(channel.snowflake).await?;
    }
    let mut repairs = Repairs::default();
    let Some(channel_id) = channel.channel_id.filter(|_| !gone.is_empty()) else {
        return Ok(repairs);
    };
    // Two stretches of a channel can overlap.
    gone.sort_unstable_by_key(|id| id.0);
    gone.dedup();
    let all = gone.len();
    if let Some(up_to) = store.kept_up_to(channel.snowflake).await? {
        let said = |id: &MessageId| slimm_discord::ids::Snowflake::from_uuid(id.0);
        gone.retain(|id| said(id).is_none_or(|number| number.unix_ms() as i64 > up_to));
    }
    if !is_shown && gone.len() > FEW {
        let detail = format!(
            "Discord shows nothing there any more, {all} messages are here; the owner of this Space decides whether they go"
        );
        job.note("many_gone", &channel.name, &detail).await?;
        store
            .ask_about_emptied(job.guild_column(), channel.snowflake, all as i64)
            .await?;
        return Ok(repairs);
    }
    repairs.removed = delete(&job.state, &job.key, channel_id, gone).await?;
    Ok(repairs)
}

/// Asks about every channel and thread that was deleted on Discord.
pub(super) async fn ask(job: &Job) -> anyhow::Result<()> {
    let store = &job.state.store;
    for name in store.ask_about_deleted(job.guild_column()).await? {
        let why =
            "deleted on Discord; the owner of this Space decides whether the copy goes as well";
        job.note("channel_gone", &name, why).await?;
    }
    Ok(())
}

async fn delete(
    state: &AppState,
    key: &[u8; 32],
    channel: ChannelId,
    messages: Vec<MessageId>,
) -> anyhow::Result<usize> {
    let mut deleted = 0;
    for id in messages {
        state.hub.wait_for_publish_headroom().await;
        let gone = state.store.delete_discord_message(key, channel, id).await?;
        deleted += usize::from(gone.deleted);
        crate::http::announce_deletion(state, (channel, id), gone).await;
    }
    Ok(deleted)
}

impl Imports {
    /// Channels that Discord has nothing of any more and the owner of the Space has to decide about.
    pub async fn gone(&self, state: &AppState) -> anyhow::Result<Vec<Gone>> {
        state.store.discord_gone().await
    }

    /// Deletes such a channel's copy in the background, or keeps it for good.
    pub async fn answer_gone(
        &self,
        state: &AppState,
        channel: ChannelId,
        delete: bool,
    ) -> Result<(), Refusal> {
        if !state.store.answer_gone(channel, delete).await? {
            return Err(Refusal::Conflict("nobody asked about that channel"));
        }
        if delete {
            spawn(state.clone());
        }
        Ok(())
    }
}

/// Goes on until nothing is left to delete; every step finds what is.
pub(super) fn spawn(state: AppState) {
    tokio::spawn(async move {
        while let Err(err) = run(&state).await {
            tracing::error!(error = %err, "messages that are gone on Discord are not all deleted yet, trying again");
            tokio::time::sleep(TRY_AGAIN_AFTER).await;
        }
    });
}

async fn run(state: &AppState) -> anyhow::Result<()> {
    while let Some(going) = state.store.next_going().await? {
        carry_out(state, &going).await?;
        state.store.end_going(going.channel).await?;
    }
    Ok(())
}

async fn carry_out(state: &AppState, going: &Going) -> anyhow::Result<()> {
    let store = &state.store;
    let key = store.discord_key().await?;
    let mut family = store.discord_family(going.channel).await?;
    // Threads go before the messages they hang off, and an emptied channel's own stay.
    family.retain(|c| going.is_deleted || c.snowflake == going.channel);
    family.reverse();
    for id in family.iter().filter_map(|channel| channel.channel_id) {
        let mut after = i64::MIN;
        while let Some((last, found)) = store
            .some_copied_messages(&key, (id, going.up_to), after)
            .await?
        {
            after = last;
            delete(state, &key, id, found).await?;
        }
        // Whatever members added keeps the channel.
        if !going.is_deleted {
            continue;
        }
        let in_order = state.hub.channel_news().await;
        if store.close_copied_channel(&key, id).await? {
            crate::http::channel_is_gone(state, (id, &[]), true, in_order).await;
        }
    }
    Ok(())
}
