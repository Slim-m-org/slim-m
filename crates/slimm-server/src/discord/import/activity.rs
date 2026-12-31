// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a copy does right now and finished last, for whoever looks at it meanwhile. It is kept in
//! memory, by number and without names: a pause leaves it as it is, and after a restart the copy
//! fills it again.

use std::collections::VecDeque;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde::{Deserialize, Serialize};
use slimm_discord::ids::Snowflake;
use tokio::time::Instant;
use uuid::Uuid;

use super::job::Job;
use super::speed::{Meter, Speed};
use crate::store::Store;
use crate::store::discord_import::{ChannelRow, written_at};
use crate::store::now_ms;

const NOW_AT_MOST: usize = 3;
const RECENT_AT_MOST: usize = 8;
/// Files come all the time and must not push everything else out.
const FILES_AT_MOST: usize = 3;
/// So long files are counted together.
const FILES_EVERY: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    /// Channels are laid out, and roles are here.
    Structure,
    People,
    Emojis,
    /// All of a channel and its threads is here.
    ChannelDone,
    /// Files that came since the last one of these.
    Files,
}

/// A channel that is being read.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Now {
    pub channel: String,
    /// The day the reading has reached, going back from today.
    pub back_to: Option<String>,
}

/// Something that is finished.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Recent {
    pub at: i64,
    pub kind: Kind,
    /// Of the channel, unless whoever asks may not be shown it.
    pub name: Option<String>,
    pub count: Option<i64>,
}

#[derive(Clone)]
struct Done {
    at: i64,
    kind: Kind,
    channel: Option<Snowflake>,
    count: i64,
}

struct Reading {
    turn: u64,
    channel: Snowflake,
    reached: Option<Snowflake>,
}

#[derive(Default)]
struct Held {
    import: Option<Uuid>,
    /// In the order they began, so that the longest ones stay in sight.
    reading: Vec<Reading>,
    turns: u64,
    recent: VecDeque<Done>,
    files: i64,
    files_since: Option<Instant>,
    meter: Meter,
    room: Option<i64>,
}

#[derive(Default)]
pub(super) struct Activity(Mutex<Held>);

/// What is known of one copy, for one look at it.
#[derive(Default)]
pub(super) struct Seen {
    now: Vec<(Snowflake, Option<Snowflake>)>,
    recent: Vec<Done>,
    pub speed: Option<Speed>,
    /// Whether files come as fast as the messages that bring them.
    pub keeps_up: bool,
    /// Bytes that are still taken, where not all files fit.
    pub room: Option<i64>,
}

impl Activity {
    /// A copy begins to work or goes on.
    pub fn begin(&self, import: Uuid) {
        let mut held = self.held();
        if held.import != Some(import) {
            *held = Held {
                import: Some(import),
                turns: held.turns,
                ..Held::default()
            };
        }
        // The pause was not slow, and there may be more room by now.
        (held.meter, held.room, held.files_since) = (Meter::default(), None, None);
    }

    /// The channel counts as being read until the answer is dropped.
    pub fn reads(self: &Arc<Self>, channel: &ChannelRow) -> Reads {
        let mut held = self.held();
        held.turns += 1;
        let turn = held.turns;
        held.reading.push(Reading {
            turn,
            channel: channel.snowflake,
            reached: None,
        });
        Reads(self.clone(), turn)
    }

    fn done(&self, kind: Kind, channel: Option<Snowflake>, count: i64) {
        self.held().push(kind, channel, count);
    }

    /// There is a file to fetch.
    pub fn files_go_on(&self) {
        self.held().meter.go_on();
    }

    /// Every file that is known of is here, and only a message can bring more.
    pub fn files_rest(&self) {
        self.held().meter.rest();
    }

    /// How long there has been a file to fetch without a rest.
    pub fn files_go_on_for(&self) -> Option<Duration> {
        self.held().meter.works_for()
    }

    pub fn files_came(&self, files: i64, bytes: i64) {
        let mut held = self.held();
        held.meter.add(files, bytes);
        held.room = held.room.map(|room| (room - bytes).max(0));
        held.files += files;
        let since = *held.files_since.get_or_insert_with(Instant::now);
        if since.elapsed() >= FILES_EVERY {
            held.tell_files();
        }
    }

    /// No more files come.
    pub fn files_are_here(&self) {
        self.held().tell_files();
    }

    pub fn has_room_for(&self, bytes: Option<u64>) {
        self.held().room = bytes.map(|bytes| bytes as i64);
    }

    pub fn seen(&self, import: Uuid) -> Seen {
        let held = self.held();
        if held.import != Some(import) {
            return Seen::default();
        }
        let now = held.reading.iter().map(|one| (one.channel, one.reached));
        Seen {
            now: now.collect(),
            recent: held.recent.iter().cloned().collect(),
            speed: held.meter.speed(),
            keeps_up: held.meter.keeps_up(),
            room: held.room,
        }
    }

    fn held(&self) -> std::sync::MutexGuard<'_, Held> {
        self.0.lock().expect("nothing panics under this lock")
    }
}

impl Held {
    fn push(&mut self, kind: Kind, channel: Option<Snowflake>, count: i64) {
        self.recent.push_front(Done {
            at: now_ms(),
            kind,
            channel,
            count,
        });
        let mut files = 0;
        self.recent.retain(|done| {
            files += usize::from(done.kind == Kind::Files);
            done.kind != Kind::Files || files <= FILES_AT_MOST
        });
        self.recent.truncate(RECENT_AT_MOST);
    }

    fn tell_files(&mut self) {
        self.files_since = None;
        let count = std::mem::take(&mut self.files);
        if count > 0 {
            self.push(Kind::Files, None, count);
        }
    }
}

pub(super) struct Reads(Arc<Activity>, u64);

impl Reads {
    /// Everything newer than this message is here.
    pub fn reached(&self, message: Snowflake) {
        let mut held = self.0.held();
        if let Some(one) = held.reading.iter_mut().find(|one| one.turn == self.1) {
            one.reached = Some(message);
        }
    }
}

impl Drop for Reads {
    fn drop(&mut self) {
        self.0.held().reading.retain(|one| one.turn != self.1);
    }
}

impl Seen {
    /// The same with the names the channels have now. Those of private threads stay out, because
    /// not everybody who may look at a copy is in them.
    pub async fn named(&self, store: &Store) -> anyhow::Result<(Vec<Now>, Vec<Recent>)> {
        let shown = self.recent.iter().filter_map(|done| done.channel);
        let read = self.now.iter().map(|(channel, _)| *channel);
        let names = store
            .names_of_open_discord_channels(read.chain(shown))
            .await?;
        let day = |message: Snowflake| {
            let mut time = slimm_discord::time::iso(written_at(message));
            time.truncate("2026-12-31".len());
            time
        };
        let now = self.now.iter().filter_map(|(channel, reached)| {
            Some(Now {
                channel: names.get(channel)?.clone(),
                back_to: reached.map(day),
            })
        });
        let recent = self.recent.iter().map(|done| Recent {
            at: done.at,
            kind: done.kind,
            name: done.channel.and_then(|id| names.get(&id).cloned()),
            count: Some(done.count),
        });
        Ok((now.take(NOW_AT_MOST).collect(), recent.collect()))
    }
}

/// Tells of a step that is over, with how much of it is here. Nothing at all is no news, and
/// neither is a step that runs once more after a pause.
pub(super) async fn tell(job: &Job, kind: Kind) -> anyhow::Result<()> {
    let (store, guild) = (&job.state.store, job.guild_column());
    let (step, count) = match kind {
        Kind::Structure => ("told_structure", store.count_discord_rooms(guild).await?),
        Kind::People => ("told_people", store.count_imported_people(guild).await?),
        Kind::Emojis => (
            "told_emojis",
            store.brought_from_discord(guild).await?.emojis,
        ),
        Kind::ChannelDone | Kind::Files => return Ok(()),
    };
    if count > 0 && store.is_first_told(job.id, guild, step).await? {
        job.activity.done(kind, None, count);
    }
    Ok(())
}

/// Tells that a channel is here with its threads, which count with it.
pub(super) async fn tell_channel(job: &Job, head: Snowflake) -> anyhow::Result<()> {
    let count = job.state.store.count_copied_in_family(head).await?;
    job.activity.done(Kind::ChannelDone, Some(head), count);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn told(activity: &Activity, import: Uuid) -> Vec<(Kind, i64)> {
        let recent = activity.seen(import).recent;
        recent.iter().map(|done| (done.kind, done.count)).collect()
    }

    #[tokio::test(start_paused = true)]
    async fn files_are_told_by_the_minute_and_leave_room_for_the_rest() {
        let (activity, import) = (Activity::default(), Uuid::from_u128(1));
        activity.begin(import);
        activity.done(Kind::People, None, 40);
        for _ in 0..6 {
            activity.files_came(30, 300);
            tokio::time::advance(FILES_EVERY).await;
            activity.files_came(2, 20);
        }
        activity.files_came(5, 50);
        let files = (Kind::Files, 32);
        assert_eq!(
            told(&activity, import),
            [files, files, files, (Kind::People, 40)]
        );
        activity.files_are_here();
        assert_eq!(told(&activity, import)[0], (Kind::Files, 5));
        activity.files_are_here();
        assert_eq!(told(&activity, import).len(), 4);
    }

    #[test]
    fn the_list_stays_short_and_is_of_one_copy() {
        let (activity, import) = (Activity::default(), Uuid::from_u128(1));
        activity.begin(import);
        activity.done(Kind::People, None, 40);
        for n in 0..20 {
            activity.done(Kind::ChannelDone, Some(Snowflake(n)), n as i64);
        }
        activity.begin(import);
        let told = told(&activity, import);
        assert_eq!((told.len(), told[0]), (8, (Kind::ChannelDone, 19)));
        assert!(told.iter().all(|(kind, _)| *kind != Kind::People));

        activity.begin(Uuid::from_u128(2));
        assert!(activity.seen(import).recent.is_empty());
        assert!(activity.seen(Uuid::from_u128(2)).recent.is_empty());
    }
}
