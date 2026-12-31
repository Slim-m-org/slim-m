// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deleting what is not on Discord any more. A message that is missing between others was
//! deleted there and goes. Where Discord shows nothing at all, or the whole channel is gone,
//! the owner of the Space says whether the copy goes too.

use std::time::Duration;

use super::check::Repairs;
use super::job::{Job, Stop};
use super::problem::{EMPTIED, Problem};
use super::{Imports, Refusal};
use crate::ids::{ChannelId, MessageId};
use crate::message_removed::RemovedMessages;
use crate::state::AppState;
use crate::store::discord_import::{ChannelRow, Going, Gone, Note, Settled};

/// So many may go in a whole copy although Discord showed nothing of their channels. A fault there
/// can empty every channel at once, so they are counted together.
const FEW: i64 = 100;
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
    // An export can leave out what an earlier one held, such as everything before some day.
    if !job.source.is_live() {
        return Ok(repairs);
    }
    let Some(channel_id) = channel.channel_id.filter(|_| !gone.is_empty()) else {
        return Ok(repairs);
    };
    // Two stretches of a channel can overlap.
    gone.sort_unstable_by_key(|id| id.0);
    gone.dedup();
    if let Some(up_to) = store.kept_up_to(channel.snowflake).await? {
        let said = |id: &MessageId| slimm_discord::ids::Snowflake::from_uuid(id.0);
        gone.retain(|id| said(id).is_none_or(|number| number.unix_ms() as i64 > up_to));
    }
    if gone.is_empty() {
        return Ok(repairs);
    }
    if !is_shown {
        // All of it would go, also what this reading was still shown.
        let messages = store
            .count_emptied(&job.key, (channel.snowflake, channel_id))
            .await?;
        store
            .note_emptied(job.guild_column(), channel.snowflake, messages)
            .await?;
        return Ok(repairs);
    }
    repairs.removed = delete(&job.state, &job.key, channel_id, gone).await?;
    Ok(repairs)
}

/// Decides about the channels that Discord showed nothing of, once all of them were read.
async fn settle_emptied(job: &Job) -> Result<(), Stop> {
    let store = &job.state.store;
    let import = store.discord_import(job.id).await?;
    let since = import.map_or(0, |import| import.created_at);
    let settled = store
        .settle_emptied(job.id, (job.guild_column(), since), FEW)
        .await?;
    let (going, asked) = match settled {
        Settled::Each { going, asked } => (going, asked),
        Settled::TooMuch { lost, all } => {
            return Err(Stop::Later(Problem::new(
                EMPTIED,
                format!(
                    "Discord shows nothing in channels that held {lost} of the {all} copied messages, which looks like a fault there, so nothing was deleted; continue later to check again: if nothing has changed, you are asked about each of these channels"
                ),
            )));
        }
    };
    for one in asked {
        let detail = format!(
            "Discord shows nothing there any more, {} messages are here; the owner of this Space decides whether they go",
            one.messages
        );
        job.note("many_gone", &one.name, &detail).await?;
    }
    if going.is_empty() {
        return Ok(());
    }
    run(&job.state).await?;
    let all = store.discord_channels(job.guild_column()).await?;
    for one in going {
        let emptied = Note {
            count: one.messages,
            ..super::job::note(
                "emptied",
                &one.name,
                "removed, because Discord shows nothing there",
            )
        };
        store.note_discord_import(job.id, &[emptied]).await?;
        // The message a thread hung off may be among them.
        if let Some(channel) = all.iter().find(|c| c.snowflake == one.channel) {
            super::posts::show_loose_threads(job, channel).await?;
        }
    }
    Ok(())
}

/// Asks about every channel and thread that Discord shows nothing of or has deleted.
pub(super) async fn ask(job: &Job) -> Result<(), Stop> {
    if !job.source.is_live() {
        return Ok(());
    }
    settle_emptied(job).await?;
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
        RemovedMessages::one((channel, id), gone)
            .announce(&state.store, &state.hub, &state.media)
            .await;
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
        (channel, question): (ChannelId, i64),
        delete: bool,
    ) -> Result<(), Refusal> {
        let store = &state.store;
        let turn = self.turn_to_write(state).await?;
        let about = (channel, question);
        if !store.answer_gone(turn, about, delete).await? {
            return Err(Refusal::Conflict(
                "this question is not open any more; look at the list again",
            ));
        }
        if delete {
            spawn(state.clone());
        }
        Ok(())
    }
}

/// Goes on until nothing is left to delete; every step finds what is.
pub(super) fn spawn(state: AppState) {
    crate::sleep::work::spawn("discord_import", async move {
        while let Err(err) = run(&state).await {
            tracing::error!(error = %err, "messages that are gone on Discord are not all deleted yet, trying again");
            tokio::time::sleep(TRY_AGAIN_AFTER).await;
        }
    });
}

async fn run(state: &AppState) -> anyhow::Result<()> {
    while let Some(going) = state.store.next_going().await? {
        carry_out(state, &going).await?;
        state.store.end_going(&going).await?;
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
        while let Some((last, found)) = store.some_copied_messages(&key, (id, going), after).await?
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
