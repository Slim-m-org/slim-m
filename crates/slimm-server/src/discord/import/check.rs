// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The second look: does every message of Discord have its place here, and the other way round?

use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound;
use slimm_discord_reader::{Cursor, ReadError};
use uuid::Uuid;

use super::job::{Check, Job};
use super::walk::{self, Trouble};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::discord_import::{ChannelRow, FIRST_LIVE_SEQ, PlacedMessage, SEQ_STEP};

/// What a second reading of a channel put right.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
struct Repairs {
    added: usize,
    removed: usize,
    edited: usize,
    unplaced: usize,
}

pub(super) async fn channel(job: &Job, channel: &ChannelRow) -> Result<(), Trouble> {
    match job.options.check {
        Check::Off => return Ok(()),
        Check::Counts if counts_agree(job, channel).await? => return Ok(()),
        Check::Counts | Check::Full => {}
    }
    let Some(channel_id) = channel.channel_id else {
        return Ok(());
    };
    let repairs = read_again(job, channel, channel_id).await?;
    if repairs != Repairs::default() {
        let Repairs {
            added,
            removed,
            edited,
            unplaced,
        } = repairs;
        let detail = format!(
            "after a second reading: {added} added, {removed} removed, {edited} edited, {unplaced} without room"
        );
        job.note("repaired", &channel.name, &detail).await?;
    }
    Ok(())
}

/// Only an equal count spares the second reading: Discord's own is not always exact,
/// and a thread's line that points at its first message is counted there.
async fn counts_agree(job: &Job, channel: &ChannelRow) -> Result<bool, Trouble> {
    let count = match job.source.count(channel.snowflake.0).await {
        Ok(count) => count,
        Err(err @ (ReadError::Ended(_) | ReadError::Token)) => return Err(err.into()),
        Err(_) => None,
    };
    let here = job
        .state
        .store
        .discord_channel(channel.snowflake)
        .await?
        .map_or(0, |row| row.copied);
    Ok(count == Some(here as u64))
}

struct Pass<'a> {
    job: &'a Job,
    channel: &'a ChannelRow,
    channel_id: ChannelId,
    /// The number of the last message found in both, from which the next hole counts down.
    above: i64,
    /// Missing ones since then, newest first.
    missing: Vec<(PlacedMessage, Option<UserId>)>,
    repairs: Repairs,
}

async fn read_again(
    job: &Job,
    channel: &ChannelRow,
    channel_id: ChannelId,
) -> Result<Repairs, Trouble> {
    let mut pass = Pass {
        job,
        channel,
        channel_id,
        above: FIRST_LIVE_SEQ,
        missing: Vec::new(),
        repairs: Repairs::default(),
    };
    let id = channel.snowflake;
    let mut cursor = channel
        .top
        .map_or(Cursor::Newest, |top| Cursor::Before(top.0 + 1));
    loop {
        let page = job.patiently(|| job.source.page(id.0, cursor, 0)).await?;
        let oldest = page.iter().filter_map(|m| inbound::id(&m["id"])).min();
        pass.page(&page).await?;
        match oldest {
            // Until an empty page: what is not seen here is taken for deleted.
            Some(oldest) => cursor = Cursor::Before(oldest.0),
            None => break,
        }
    }
    pass.remove_between(0).await?;
    let bottom = pass.above - (pass.missing.len() as i64 + 1) * SEQ_STEP;
    pass.fill(bottom).await?;
    Ok(pass.repairs)
}

impl Pass<'_> {
    async fn page(&mut self, page: &[Value]) -> Result<(), Trouble> {
        let store = &self.job.state.store;
        let read = walk::read(self.job, page);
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
            self.fill(here.seq).await?;
            self.above = here.seq;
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

    async fn fill(&mut self, below: i64) -> Result<(), Trouble> {
        if self.missing.is_empty() {
            return Ok(());
        }
        let missing = std::mem::take(&mut self.missing);
        let place = (self.channel.snowflake, self.channel_id);
        let _turn = self.job.writing.lock().await;
        let store = &self.job.state.store;
        match store
            .fill_discord_hole(&self.job.key, place, (below, self.above), &missing)
            .await?
        {
            Some(added) => self.repairs.added += added,
            None => self.repairs.unplaced += missing.len(),
        }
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
            .discord_messages_between(self.channel_id, below, self.above)
            .await?;
        for id in between.into_iter().filter(is_copied) {
            let gone = store
                .delete_discord_message(&self.job.key, self.channel.snowflake, id)
                .await?;
            for hex in gone.freed_attachments {
                crate::blobs::release(store, &self.job.state.media, &hex).await;
            }
            self.repairs.removed += 1;
        }
        Ok(())
    }
}
