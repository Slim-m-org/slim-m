// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Answers from here to Discord: who may send one, and how everybody hears what became of it.

use std::sync::Arc;
use std::time::{Duration, Instant};

use slimm_discord_reader::ReadError;

use super::job::Job;
use super::{Links, Trouble, rights, text};
use crate::hub::{Event, MessageEvent};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::state::AppState;
use crate::store::discord_link::{LinkState, Pair, ReplyState, Waiting, Writer};
use crate::store::{Message, now_ms};

/// Whoever asks waits no longer than this for Discord to say whether somebody is a member there.
const ASK_FOR: Duration = Duration::from_secs(3);

/// An answer that could not go for so long is refused, and its author decides again.
const LASTS_MS: i64 = 60 * 60 * 1000;

/// Why an answer cannot go to Discord. It is not stored then.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum NoAnswer {
    /// What it answers did not come from there, or nothing goes there from this channel now.
    NotOnDiscord,
    /// Its author has no linked account that is a member there.
    NoAccount,
    /// Its author sent so many there that others would wait behind them.
    TooMany(Duration),
}

/// Whether somebody proved who they are there and is a member now.
pub(super) fn is_member(writer: &Writer) -> bool {
    writer.discord.is_some() && writer.is_there && !writer.is_banned_there && !writer.is_program
}

impl Links {
    /// The running link, unless it is just signing in.
    pub(super) fn job_now(&self) -> Option<Arc<Job>> {
        let live = self.0.live.try_lock().ok()?;
        live.as_ref().and_then(|live| live.job.clone())
    }

    /// Whether this member can answer on Discord at all: whether the channel lets them is asked
    /// when it goes.
    pub(crate) async fn can_reply(&self, state: &AppState, user: UserId) -> anyhow::Result<bool> {
        let store = &state.store;
        let link = store.latest_discord_link().await?;
        let is_open = link.is_some_and(|link| {
            link.state == LinkState::Running && link.may_write && !link.is_ending
        });
        if !is_open {
            return Ok(false);
        }
        let Some(writer) = store.discord_writer(user).await? else {
            return Ok(false);
        };
        if is_member(&writer) {
            return Ok(true);
        }
        // Somebody who joined there or linked their account since is not known yet.
        let Some(job) = self.job_now().filter(|_| writer.discord.is_some()) else {
            return Ok(false);
        };
        let asked = tokio::time::timeout(ASK_FOR, job.writer_of(user)).await;
        Ok(matches!(asked, Ok(Ok(Some(writer))) if is_member(&writer)))
    }

    pub(crate) async fn may_answer(
        &self,
        state: &AppState,
        (user, channel): (UserId, ChannelId),
        (to, text): (Option<MessageId>, &str),
    ) -> anyhow::Result<Result<(), NoAnswer>> {
        let known = match to {
            Some(to) => state.store.message_on_discord(to).await?,
            None => Default::default(),
        };
        // One in another channel is refused where every answer is.
        if !known.is_answerable || state.store.discord_sync_of(channel).await?.is_none() {
            return Ok(Err(NoAnswer::NotOnDiscord));
        }
        if !self.can_reply(state, user).await? {
            return Ok(Err(NoAnswer::NoAccount));
        }
        let taken = self
            .0
            .shares
            .take((user, channel), text::parts(text).len(), Instant::now());
        Ok(taken.map_err(NoAnswer::TooMany))
    }

    /// Its author asks once more for one that was refused. One that is there or on its way
    /// stays as it is, and so does one that could not go now either.
    pub(crate) async fn answer_again(
        &self,
        state: &AppState,
        (author, message): (UserId, &Message),
    ) -> anyhow::Result<()> {
        if state.store.discord_reply(message.id).await? != Some(ReplyState::Refused) {
            return Ok(());
        }
        let place = (author, message.channel_id);
        let may = self.may_answer(state, place, (message.reply_to_id, &message.content));
        if may.await?.is_ok() {
            is_now(state, message.id, ReplyState::Waiting).await?;
            if let Some(job) = self.job_now() {
                job.news_here.notify_one();
            }
        }
        Ok(())
    }
}

/// Writes down what became of an answer and tells everybody who reads it.
pub(super) async fn is_now(
    state: &AppState,
    message: MessageId,
    now: ReplyState,
) -> anyhow::Result<()> {
    if let Some((message, op_seq)) = state.store.set_discord_reply(message, now).await? {
        tell(state, message, op_seq).await?;
    }
    Ok(())
}

async fn tell(state: &AppState, message: Message, op_seq: i64) -> anyhow::Result<()> {
    let forwarded = state.store.forwards_for_messages(&[message.id]).await?;
    let forwarded = forwarded.into_iter().next();
    state.hub.publish(Event::Message(MessageEvent::Edited {
        message: Arc::new(message),
        op_seq,
        forwarded: forwarded.map(|(_, summary)| Arc::new(summary)),
        call: None,
        lookups: Default::default(),
    }));
    Ok(())
}

/// Whether it waited so long that it would answer nobody any more.
pub(super) fn is_late(waiting: &Waiting) -> bool {
    now_ms() - waiting.created_at > LASTS_MS
}

/// After a look at an answer nothing is left to do: it is there, or it never goes by itself.
pub(super) async fn settle(job: &Job, message: MessageId) -> anyhow::Result<()> {
    let store = &job.state.store;
    if store.discord_reply(message).await? != Some(ReplyState::Waiting) {
        return Ok(());
    }
    let is_there = store
        .discord_pairs(message)
        .await?
        .iter()
        .any(Pair::is_there);
    let now = match is_there {
        true => ReplyState::Sent,
        false => ReplyState::Refused,
    };
    is_now(&job.state, message, now).await
}

/// An answer that does not work is refused instead of set aside, and whoever wrote it sees that.
/// False for everything else, and while it is still worth a try.
pub(super) async fn gives_up(
    job: &Job,
    (channel, waiting): (ChannelId, &Waiting),
    (trouble, is_over): (&Trouble, bool),
) -> anyhow::Result<bool> {
    let store = &job.state.store;
    if store.discord_reply(waiting.message).await? != Some(ReplyState::Waiting) {
        return Ok(false);
    }
    let is_forbidden = matches!(trouble, Trouble::There(ReadError::Forbidden));
    if !is_forbidden && !is_over {
        return Ok(false);
    }
    if let Some(linked) = store.discord_link_channel(channel).await?
        && is_forbidden
    {
        rights::may_not_write(job, &linked).await?;
    }
    settle(job, waiting.message).await?;
    Ok(true)
}

/// Nothing is carried from now on, and an answer that arrives days later answers nobody.
pub(super) async fn refuse_waiting(state: &AppState) -> anyhow::Result<()> {
    for message in state.store.waiting_discord_replies().await? {
        is_now(state, message, ReplyState::Refused).await?;
    }
    Ok(())
}
