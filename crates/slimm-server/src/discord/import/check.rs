// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The second look: does every message of Discord have its place here, and the other way round?

use std::collections::HashMap;

use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound;
use slimm_discord_reader::Cursor;
use uuid::Uuid;

use super::family::{EVERYTHING, Span, id_at};
use super::job::Job;
use super::rights;
use super::walk::{self, Trouble};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::discord_import::{ChannelRow, FIRST_LIVE_SEQ, PlacedMessage, written_at};

/// What a second reading of a channel put right.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub(super) struct Repairs {
    added: usize,
    removed: usize,
    edited: usize,
    unplaced: usize,
    restored: usize,
}

impl Repairs {
    pub fn add(&mut self, more: Self) {
        self.added += more.added;
        self.removed += more.removed;
        self.edited += more.edited;
        self.unplaced += more.unplaced;
        self.restored += more.restored;
    }
}

pub(super) async fn note(job: &Job, channel: &ChannelRow, repairs: Repairs) -> anyhow::Result<()> {
    if repairs == Repairs::default() {
        return Ok(());
    }
    let Repairs {
        added,
        removed,
        edited,
        unplaced,
        restored,
    } = repairs;
    let detail = format!(
        "after a second reading: {added} added, {removed} removed, {edited} edited, {restored} brought back, {unplaced} without room"
    );
    job.note("repaired", &channel.name, &detail).await
}

struct Pass<'a> {
    job: &'a Job,
    channel: &'a ChannelRow,
    channel_id: ChannelId,
    /// The number of the last message found in both, from which the next hole counts down.
    above: i64,
    /// Everything of Discord's below this and above the last one found was deleted there.
    roof: i64,
    /// Missing ones since then, newest first.
    missing: Vec<(PlacedMessage, Option<UserId>)>,
    /// What is here and was not on Discord any more.
    gone: &'a mut Vec<MessageId>,
    repairs: Repairs,
}

/// Reads a stretch of a channel again and makes what is here equal to it, but for what was
/// deleted on Discord: that is only collected, so that somebody looks at the sum of it.
pub(super) async fn read_again(
    job: &Job,
    channel: &ChannelRow,
    (from, until): Span,
    gone: &mut Vec<MessageId>,
) -> Result<Repairs, Trouble> {
    let Some(channel_id) = channel.channel_id else {
        return Ok(Repairs::default());
    };
    let store = &job.state.store;
    let is_whole = until == EVERYTHING.1;
    let above = match is_whole {
        true => None,
        false => store.first_discord_seq_from(channel_id, until).await?,
    };
    let above = above.unwrap_or(FIRST_LIVE_SEQ);
    let mut pass = Pass {
        job,
        channel,
        channel_id,
        above,
        // What was caught up with later stands above the first live number.
        roof: if is_whole { i64::MAX } else { above },
        missing: Vec::new(),
        gone,
        repairs: Repairs::default(),
    };
    let id = channel.snowflake;
    let mut seen = None;
    let mut cursor = match is_whole {
        true => Cursor::Before(walk::newest_of(job, channel).await?.0 + 1),
        false => Cursor::Before(id_at(until)),
    };
    loop {
        let page = job.patiently(|| job.source.page(id.0, cursor, 0)).await?;
        let oldest = page.iter().filter_map(|m| inbound::id(&m["id"])).min();
        pass.page(&page).await?;
        seen = oldest.or(seen);
        match oldest {
            // Missing ones need the next that is here below them, or the end.
            Some(oldest) if written_at(oldest) < from && pass.missing.is_empty() => break,
            Some(oldest) => cursor = Cursor::Before(oldest.0),
            // Only an empty page is the end: what is not seen here is taken for deleted.
            None => {
                rights::is_end(job, channel, seen).await?;
                pass.remove_between(0).await?;
                pass.fill(None).await?;
                break;
            }
        }
    }
    Ok(pass.repairs)
}

impl Pass<'_> {
    async fn page(&mut self, page: &[Value]) -> Result<(), Trouble> {
        let store = &self.job.state.store;
        let read = walk::read(self.job, page);
        store
            .note_uneven_discord_messages(&self.job.key, self.channel.snowflake, &read.uneven)
            .await?;
        let ids: Vec<Uuid> = read.messages.iter().map(|m| m.id).collect();
        let held = store.held_discord_messages(&ids).await?;
        let known = walk::accounts(self.job, &read.messages);
        let new: Vec<_> = read
            .people
            .iter()
            .filter(|p| {
                read.messages
                    .iter()
                    .any(|m| m.author == Some(Snowflake(p.snowflake)) && !held.contains_key(&m.id))
            })
            .cloned()
            .collect();
        let saved = store.save_imported_people(&self.job.key, &new).await?;
        walk::remember(self.job, &new, &saved);
        let known: HashMap<_, _> = known.into_iter().chain(saved).collect();
        let author_of = |m: &PlacedMessage| m.author.and_then(|id| known.get(&id).copied());
        let mut back = Vec::new();
        for message in read.messages {
            let Some(here) = held.get(&message.id) else {
                let author = author_of(&message);
                self.missing.push((message, author));
                continue;
            };
            self.remove_between(here.seq).await?;
            self.fill(Some(here.seq)).await?;
            (self.above, self.roof) = (here.seq, here.seq);
            if self.went_with_channel(here.deleted_at) {
                let author = author_of(&message);
                back.push((message, author));
                continue;
            }
            let changed = message
                .edited_at
                .filter(|at| here.edited_at.is_none_or(|known| known < *at));
            if let Some(at) = changed.filter(|_| here.deleted_at.is_none()) {
                store
                    .edit_discord_message(message.id, &message.content, at)
                    .await?;
                self.repairs.edited += 1;
            }
        }
        if !back.is_empty() {
            let place = (self.channel.snowflake, self.channel_id);
            let _turn = self.job.writing.lock().await;
            self.repairs.restored += store
                .restore_discord_messages(&self.job.key, place, &back)
                .await?;
            self.job.new_files.notify_waiters();
        }
        Ok(())
    }

    /// Whether a message was deleted with its channel, which is back, and not on its own before.
    fn went_with_channel(&self, deleted_at: Option<i64>) -> bool {
        let revived = self.channel.revived_at;
        revived.is_some_and(|since| deleted_at.is_some_and(|at| at >= since))
    }

    async fn fill(&mut self, below: Option<i64>) -> Result<(), Trouble> {
        if self.missing.is_empty() {
            return Ok(());
        }
        let missing = std::mem::take(&mut self.missing);
        let place = (self.channel.snowflake, self.channel_id);
        let _turn = self.job.writing.lock().await;
        let store = &self.job.state.store;
        let added = store
            .fill_discord_hole(&self.job.key, place, (below, self.above), &missing)
            .await?;
        self.repairs.added += added;
        self.repairs.unplaced += missing.len() - added;
        self.job.new_files.notify_waiters();
        Ok(())
    }

    /// What is here between two neighbours of Discord's was deleted there meanwhile.
    async fn remove_between(&mut self, below: i64) -> Result<(), Trouble> {
        let store = &self.job.state.store;
        // The line a loose thread hangs off was made here and is not Discord's to miss.
        let is_copied = |id: &MessageId| {
            Snowflake::from_uuid(id.0)
                .is_some_and(|s| s.is_imported(id.0, Kind::Message, &self.job.key))
        };
        let between = store
            .discord_messages_between(self.channel_id, below, self.roof)
            .await?;
        self.gone.extend(between.into_iter().filter(is_copied));
        Ok(())
    }
}

/// This many may go without anybody looking at it, whatever the size of the channel.
const FEW: usize = 100;
/// Of a larger channel, one in so many.
const SMALL_SHARE: usize = 20;

/// Deletes here what was deleted on Discord. When that would be a good part of the channel, or
/// all of it, something else may be wrong, so it only says so.
pub(super) async fn remove(
    job: &Job,
    channel: &ChannelRow,
    gone: Vec<MessageId>,
) -> anyhow::Result<Repairs> {
    let mut repairs = Repairs::default();
    let Some(channel_id) = channel.channel_id.filter(|_| !gone.is_empty()) else {
        return Ok(repairs);
    };
    let held = channel.copied.max(0) as usize;
    if gone.len() > FEW.max(held / SMALL_SHARE) || gone.len() >= held {
        let detail = format!(
            "{} of {held} messages are not on Discord any more; none of them was deleted here",
            gone.len()
        );
        job.note("many_gone", &channel.name, &detail).await?;
        return Ok(repairs);
    }
    let store = &job.state.store;
    for id in gone {
        let gone = store
            .delete_discord_message(&job.key, channel_id, id)
            .await?;
        crate::http::announce_deletion(&job.state, (channel_id, id), gone).await;
        repairs.removed += 1;
    }
    Ok(repairs)
}
