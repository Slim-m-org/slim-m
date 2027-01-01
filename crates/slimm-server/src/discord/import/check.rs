// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The second look: does every message of Discord have its place here, and the other way round?

use std::collections::HashMap;

use serde::{Deserialize, Serialize};
use serde_json::Value;
use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound;
use slimm_discord_reader::Cursor;
use uuid::Uuid;

use super::family::{EVERYTHING, Span, id_at};
use super::job::{self, Job};
use super::rights::{self, End};
use super::walk::{self, Trouble};
use super::words;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::discord_import::{
    Below, ChannelRow, FIRST_LIVE_SEQ, Note, PlacedMessage, Resumed, SEQ_STEP, SecondLook,
    written_at,
};

/// What a second reading of a channel put right.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub(super) struct Repairs {
    added: usize,
    /// Those of them that were said only after the first reading began.
    #[serde(default)]
    new: usize,
    pub removed: usize,
    edited: usize,
    unplaced: usize,
    restored: usize,
    recounted: usize,
}

impl Repairs {
    pub fn has_fewer(&self) -> bool {
        self.removed > 0
    }

    pub fn has_new(&self) -> bool {
        self.added + self.restored > 0
    }

    pub fn add(&mut self, more: Self) {
        self.added += more.added;
        self.new += more.new;
        self.removed += more.removed;
        self.edited += more.edited;
        self.unplaced += more.unplaced;
        self.restored += more.restored;
        self.recounted += more.recounted;
    }
}

pub(super) async fn note(job: &Job, channel: &ChannelRow, repairs: Repairs) -> anyhow::Result<()> {
    if repairs == Repairs::default() {
        return Ok(());
    }
    let store = &job.state.store;
    if repairs.unplaced > 0 {
        let why = "are missing: there is no place left between the messages around them";
        let missing = Note {
            count: repairs.unplaced as i64,
            ..job::note("no_room", &channel.name, why)
        };
        store.note_discord_import(job.id, &[missing]).await?;
    }
    // Edits, reactions, deletions and what was said since are no faults of the first reading.
    let missed = repairs.added.saturating_sub(repairs.new);
    if missed + repairs.restored == 0 {
        return Ok(());
    }
    let mut said = Vec::new();
    if missed > 0 {
        said.push(format!("{missed} added that the first reading missed"));
    }
    if repairs.restored > 0 {
        said.push(format!("{} brought back", repairs.restored));
    }
    let repaired = Note {
        count: (missed + repairs.restored) as i64,
        ..job::note("repaired", &channel.name, &said.join(", "))
    };
    store.note_discord_import(job.id, &[repaired]).await
}

/// So many missing messages are kept before they are written.
const HELD_AT_MOST: usize = 1000;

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
    missed: &'a mut Missed,
    /// So many of those are written down already.
    noted: usize,
    repairs: Repairs,
    is_newest: bool,
}

/// What is here and was not on Discord any more, and whether Discord showed anything at all.
#[derive(Default)]
pub(super) struct Missed {
    pub gone: Vec<MessageId>,
    pub is_shown: bool,
    /// What is missing above everything of Discord's that is here was said last, so it goes after
    /// what members wrote here before it.
    pub is_newest: bool,
}

/// Reads a stretch of a channel again and makes what is here equal to it, but for what was
/// deleted on Discord: that is only collected, so that somebody looks at the sum of it.
pub(super) async fn read_again(
    job: &Job,
    channel: &ChannelRow,
    (from, until): Span,
    missed: &mut Missed,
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
    let mut pass = Pass {
        job,
        channel,
        channel_id,
        above: above.unwrap_or(FIRST_LIVE_SEQ),
        // What was caught up with later stands above the first live number.
        roof: above.unwrap_or(i64::MAX),
        missing: Vec::new(),
        noted: missed.gone.len(),
        is_newest: missed.is_newest,
        missed,
        repairs: Repairs::default(),
    };
    let id = channel.snowflake;
    // Only the reading of everything is long enough to be worth going on with.
    let is_kept = (from, until) == EVERYTHING;
    let resumed = match is_kept {
        true => store.discord_second_look(id).await?,
        false => None,
    };
    let mut seen = None;
    let mut below = match (resumed, is_whole) {
        (Some(resumed), _) => {
            seen = resumed.look.before;
            pass.go_on(resumed)?;
            match seen {
                Some(before) => before,
                None => return Ok(pass.repairs),
            }
        }
        (None, true) => Snowflake(walk::newest_of(job, channel).await?.0 + 1),
        (None, false) => Snowflake(id_at(until)),
    };
    let mut older = None;
    let reads = job.activity.reads(channel);
    loop {
        let page = match older.take() {
            Some(page) => page,
            None => words::page(job, (id, Cursor::Before(below.0)), 0).await?,
        };
        let oldest = page.iter().filter_map(|m| inbound::id(&m["id"])).min();
        if !page.is_empty() && !pass.missed.is_shown {
            // At once: an answer to the old question would delete what is being shown.
            store.is_not_gone(id).await?;
            pass.missed.is_shown = true;
        }
        pass.page(&page).await?;
        pass.fill_some().await?;
        seen = oldest.or(seen);
        oldest.iter().for_each(|oldest| reads.reached(*oldest));
        // What is missing is held in memory until its place is known.
        match oldest {
            Some(_) if is_kept && pass.missing.is_empty() => pass.save(oldest, page.len()).await?,
            _ => store.was_read_again(id, page.len() as i64).await?,
        }
        match oldest {
            // Missing ones need the next that is here below them, or the end.
            Some(oldest) if written_at(oldest) < from && pass.missing.is_empty() => break,
            Some(oldest) => below = oldest,
            // What is not seen here is taken for deleted, so the end has to be sure.
            None => {
                match rights::end(job, channel, (seen, below)).await? {
                    End::More(page) => {
                        older = Some(page);
                        continue;
                    }
                    End::Emptied => pass.missed.is_shown = false,
                    End::Reached => {}
                }
                pass.remove_between(0).await?;
                pass.fill(None).await?;
                if is_kept {
                    pass.save(None, 0).await?;
                }
                break;
            }
        }
    }
    Ok(pass.repairs)
}

impl Pass<'_> {
    /// Takes up what an earlier run of this copy had found.
    fn go_on(&mut self, resumed: Resumed) -> anyhow::Result<()> {
        let Resumed {
            look,
            gone,
            deleted,
        } = resumed;
        (self.above, self.roof) = (look.above, look.roof);
        self.repairs = serde_json::from_str(&look.repairs)?;
        // Before the end nothing is deleted by the copy, so somebody here did.
        if look.before.is_none() {
            self.repairs.removed += deleted;
        }
        self.missed.is_shown |= look.is_shown;
        self.missed.gone.extend(gone);
        self.noted = self.missed.gone.len();
        Ok(())
    }

    /// Writes down that everything down to `before` is dealt with.
    async fn save(&mut self, before: Option<Snowflake>, read: usize) -> anyhow::Result<()> {
        let look = SecondLook {
            before,
            above: self.above,
            roof: self.roof,
            is_shown: self.missed.is_shown,
            repairs: serde_json::to_string(&self.repairs)?,
        };
        let since = (read as i64, &self.missed.gone[self.noted..]);
        let store = &self.job.state.store;
        store
            .save_discord_second_look(self.channel.snowflake, &look, since)
            .await?;
        self.noted = self.missed.gone.len();
        Ok(())
    }

    async fn page(&mut self, page: &[Value]) -> Result<(), Trouble> {
        let store = &self.job.state.store;
        let read = walk::read(self.job, page);
        store
            .note_uneven_discord_messages(&self.job.key, self.channel.snowflake, &read.uneven)
            .await?;
        let ids: Vec<Uuid> = read.messages.iter().map(|m| m.id).collect();
        let held = store.held_discord_messages(self.channel_id, &ids).await?;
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
        let saved = store.save_imported_people(self.job.server(), &new).await?;
        walk::remember(self.job, &new, &saved);
        let known: HashMap<_, _> = known.into_iter().chain(saved).collect();
        let author_of = |m: &PlacedMessage| m.author.and_then(|id| known.get(&id).copied());
        let deleted = read.messages.iter().filter(|m| {
            let here = held.get(&m.id);
            here.is_some_and(|here| here.deleted_at.is_some())
        });
        let deleted: Vec<_> = deleted.map(|m| m.snowflake).collect();
        // Deleted by a copy that Discord did not show them to, and by nobody else.
        let taken_for_gone = store
            .discord_messages_taken_for_gone(self.channel.snowflake, &deleted)
            .await?;
        let mut back = Vec::new();
        let mut stay = Vec::new();
        for message in read.messages {
            let Some(here) = held.get(&message.id) else {
                let author = author_of(&message);
                self.missing.push((message, author));
                continue;
            };
            self.remove_between(here.seq).await?;
            self.fill(Some(here.seq)).await?;
            (self.above, self.roof) = (here.seq, here.seq);
            if self.went_with_channel(here.deleted_at)
                || taken_for_gone.contains(&message.snowflake)
            {
                let author = author_of(&message);
                back.push((message, author));
                continue;
            }
            if here.deleted_at.is_some() {
                continue;
            }
            let is_newer = message
                .edited_at
                .is_some_and(|at| here.edited_at.is_none_or(|known| known < at));
            // Copied while Discord sent no text, so it never was here whole.
            let was_empty = here.is_blank && message.has_content();
            if is_newer || was_empty {
                let _turn = self.job.writing.lock().await;
                store
                    .edit_discord_message(self.channel.snowflake, &message)
                    .await?;
                self.repairs.edited += 1;
                self.job.new_files.notify_waiters();
            }
            stay.push(message);
        }
        self.repairs.recounted += store.recount_discord_messages(&stay).await?;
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

    /// Writes the upper part of a hole that is still being read, so that a large one never is in
    /// memory whole. Its messages keep the distance the walk leaves, and where there is not that
    /// much room, half of it stays free for what comes.
    async fn fill_some(&mut self) -> Result<(), Trouble> {
        let store = &self.job.state.store;
        // They are written oldest first, which is the one that is read last.
        if self.is_newest && self.roof == i64::MAX {
            return Ok(());
        }
        while self.missing.len() >= HELD_AT_MOST {
            // Copied ones above the hole that were not met yet would end up on its wrong side.
            let above = store
                .discord_messages_between(self.channel_id, self.above - 1, self.roof)
                .await?;
            if above.iter().any(|id| self.is_copied(id)) {
                return Ok(());
            }
            let room = self.missing.len() as i64 + 1;
            let below = store
                .next_message_below(self.channel_id, self.above)
                .await?;
            let Some(below) = below else {
                let low = self.above - room * SEQ_STEP;
                self.fill(Some(low)).await?;
                (self.above, self.roof) = (low + 1, low + 1);
                return Ok(());
            };
            let newer = self
                .missing
                .partition_point(|(m, _)| self.is_after(m, &below));
            if newer == self.missing.len() {
                let half = below.seq + (self.above - below.seq) / 2;
                let low = half.max(self.above - room * SEQ_STEP);
                self.fill(Some(low)).await?;
                (self.above, self.roof) = (low + 1, low + 1);
                return Ok(());
            }
            // Discord was read past the one below without meeting it, so it is gone there.
            let older = self.missing.split_off(newer);
            self.fill(Some(below.seq)).await?;
            self.missing = older;
            if below.is_live && self.is_copied(&below.id) {
                self.missed.gone.push(below.id);
            }
            (self.above, self.roof) = (below.seq, below.seq);
        }
        Ok(())
    }

    /// The line a loose thread hangs off was made here and is not Discord's to miss.
    fn is_copied(&self, id: &MessageId) -> bool {
        self.number_of(id).is_some()
    }

    fn number_of(&self, id: &MessageId) -> Option<Snowflake> {
        Snowflake::imported_from(id.0, Kind::Message, &self.job.key)
    }

    /// Whether Discord has a message after the one here. A copied one may show a later time than
    /// it has there, so only its number counts.
    fn is_after(&self, message: &PlacedMessage, below: &Below) -> bool {
        match self.number_of(&below.id) {
            Some(number) => message.snowflake > number,
            None => message.created_at > below.created_at,
        }
    }

    async fn fill(&mut self, below: Option<i64>) -> Result<(), Trouble> {
        if self.missing.is_empty() {
            return Ok(());
        }
        let missing = std::mem::take(&mut self.missing);
        let place = (self.channel.snowflake, self.channel_id);
        let _turn = self.job.writing.lock().await;
        let store = &self.job.state.store;
        // Discord has nothing newer that is here, and no number is left under the live ones.
        let is_newest = self.roof == i64::MAX
            && (self.is_newest
                || below.is_some_and(|below| below + missing.len() as i64 >= self.above));
        let added = match is_newest {
            true => self.append(place, missing.clone()).await?,
            false => {
                store
                    .fill_discord_hole(&self.job.key, place, (below, self.above), &missing)
                    .await?
            }
        };
        self.repairs.added += added;
        let is_new = |m: &PlacedMessage| self.channel.top.is_some_and(|top| m.snowflake > top);
        if !self.is_newest {
            let new = missing.iter().filter(|(m, _)| is_new(m)).count();
            self.repairs.new += new.min(added);
        }
        let mut unplaced = missing.len() - added;
        if unplaced > 0 {
            let numbers = missing.iter().map(|(m, _)| m.snowflake);
            let taken = store.discord_ids_taken(place.0, numbers).await?;
            unplaced = unplaced.saturating_sub(taken);
        }
        self.repairs.unplaced += unplaced;
        self.job.new_files.notify_waiters();
        Ok(())
    }

    /// What was said last goes after everything that is here, `missing` being newest first.
    async fn append(
        &self,
        place: (Snowflake, ChannelId),
        mut missing: Vec<(PlacedMessage, Option<UserId>)>,
    ) -> anyhow::Result<usize> {
        missing.reverse();
        let mut added = 0;
        for some in missing.chunks(walk::PAGE) {
            let store = &self.job.state.store;
            added += store
                .append_discord_messages(&self.job.key, place, some, None)
                .await?;
        }
        Ok(added)
    }

    /// What is here between two neighbours of Discord's was deleted there meanwhile.
    async fn remove_between(&mut self, below: i64) -> Result<(), Trouble> {
        let store = &self.job.state.store;
        let between = store
            .discord_messages_between(self.channel_id, below, self.roof)
            .await?;
        let gone: Vec<_> = between
            .into_iter()
            .filter(|id| self.is_copied(id))
            .collect();
        self.missed.gone.extend(gone);
        Ok(())
    }
}
