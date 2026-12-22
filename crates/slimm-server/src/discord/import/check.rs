// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The second look: does every message of Discord have its place here, and the other way round?

use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound;
use slimm_discord_reader::Cursor;
use uuid::Uuid;

use super::family::{EVERYTHING, Span, id_at};
use super::job::Job;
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
}

impl Repairs {
    pub fn add(&mut self, more: Self) {
        self.added += more.added;
        self.removed += more.removed;
        self.edited += more.edited;
        self.unplaced += more.unplaced;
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
    } = repairs;
    let detail = format!(
        "after a second reading: {added} added, {removed} removed, {edited} edited, {unplaced} without room"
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
    repairs: Repairs,
}

/// Reads a stretch of a channel again and makes what is here equal to it.
pub(super) async fn read_again(
    job: &Job,
    channel: &ChannelRow,
    (from, until): Span,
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
        repairs: Repairs::default(),
    };
    let id = channel.snowflake;
    let mut cursor = match is_whole {
        true => Cursor::Before(walk::newest_of(job, channel).await?.0 + 1),
        false => Cursor::Before(id_at(until)),
    };
    loop {
        let page = job.patiently(|| job.source.page(id.0, cursor, 0)).await?;
        let oldest = page.iter().filter_map(|m| inbound::id(&m["id"])).min();
        pass.page(&page).await?;
        match oldest {
            // Missing ones need the next that is here below them, or the end.
            Some(oldest) if written_at(oldest) < from && pass.missing.is_empty() => break,
            Some(oldest) => cursor = Cursor::Before(oldest.0),
            // Only an empty page is the end: what is not seen here is taken for deleted.
            None => {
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
        for message in read.messages {
            let Some(here) = held.get(&message.id) else {
                let author = message.author.and_then(|id| {
                    known
                        .get(&id)
                        .or_else(|| saved.iter().find(|(s, _)| *s == id).map(|(_, u)| u))
                        .copied()
                });
                self.missing.push((message, author));
                continue;
            };
            self.remove_between(here.seq).await?;
            self.fill(Some(here.seq)).await?;
            (self.above, self.roof) = (here.seq, here.seq);
            let changed = message
                .edited_at
                .filter(|at| here.edited_at.is_none_or(|known| known < *at));
            if let Some(at) = changed.filter(|_| !here.is_deleted) {
                store
                    .edit_discord_message(message.id, &message.content, at)
                    .await?;
                self.repairs.edited += 1;
            }
        }
        Ok(())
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
        for id in between.into_iter().filter(is_copied) {
            let gone = store
                .delete_discord_message(&self.job.key, self.channel_id, id)
                .await?;
            crate::http::announce_deletion(&self.job.state, (self.channel_id, id), gone).await;
            self.repairs.removed += 1;
        }
        Ok(())
    }
}
