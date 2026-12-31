// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How much every channel holds, counted while somebody chooses. Discord counts one channel at a
//! time, so in a large server that goes on behind the first answer and later ones have more.

use std::collections::HashMap;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use futures_util::StreamExt;
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound_space::{Channel, Place};
use slimm_discord_reader::{ReadError, Source};
use tokio::sync::watch;
use tokio::task::AbortHandle;
use tokio::time::Instant;

use super::privates::MOST;
use crate::arrange::Arrange as _;

/// How long the first answer waits, so that a small server is counted in it.
const WAITS: Duration = Duration::from_secs(10);
/// Older counts are made again when somebody looks.
const GOOD_FOR: Duration = Duration::from_secs(10 * 60);
/// Discord may only have been busy, so what it did not count is soon asked for again.
const HOLES_GOOD_FOR: Duration = Duration::from_secs(60);
const AT_ONCE: usize = 8;

/// `None` where Discord did not say.
type Counted = HashMap<Snowflake, Option<u64>>;

#[derive(Clone, Default)]
struct Found {
    messages: Counted,
    private: Counted,
}

pub(super) struct Counts {
    seen: Seen,
    task: AbortHandle,
}

impl Drop for Counts {
    fn drop(&mut self) {
        self.task.abort();
    }
}

/// What is counted so far, for one look at it.
#[derive(Clone)]
pub(super) struct Seen {
    began: Instant,
    found: Arc<Mutex<Found>>,
    is_done: watch::Receiver<bool>,
}

pub(super) fn has_messages(channel: &Channel) -> bool {
    matches!(channel.place, Place::Text | Place::Voice | Place::Forum)
}

/// Private threads exist in ordinary channels alone.
fn has_private(channel: &Channel) -> bool {
    channel.kind == 0
}

impl Counts {
    /// `before` is how much each channel held for an earlier copy.
    pub fn begin(
        source: Arc<dyn Source>,
        channels: &[Channel],
        before: &HashMap<Snowflake, i64>,
    ) -> Self {
        let found = Arc::new(Mutex::new(Found::default()));
        let (done, is_done) = watch::channel(false);
        let mut holding: Vec<Channel> = channels
            .iter()
            .filter(|channel| has_messages(channel))
            .cloned()
            .collect();
        holding.arrange_by_key(|channel| std::cmp::Reverse(guess(channel, before)));
        let into = found.clone();
        let task = crate::blocking::detached(async move {
            tokio::join!(
                messages(&source, &holding, &into),
                private_threads(&source, &holding, &into)
            );
            done.send(true).ok();
        });
        Self {
            seen: Seen {
                began: Instant::now(),
                found,
                is_done,
            },
            task: task.abort_handle(),
        }
    }

    pub fn is_old(&self) -> bool {
        let age = self.seen.began.elapsed();
        let found = self.seen.found.lock();
        let found = found.expect("nothing panics under this lock");
        let has_holes = found.messages.values().any(Option::is_none);
        *self.seen.is_done.borrow() && age > if has_holes { HOLES_GOOD_FOR } else { GOOD_FOR }
    }

    pub fn seen(&self) -> Seen {
        self.seen.clone()
    }
}

/// Which channels hold the most, before anything is counted: by the last time, else by how long
/// people have been writing there.
fn guess(channel: &Channel, before: &HashMap<Snowflake, i64>) -> (i64, u64) {
    let since = channel.last_message.map_or(0, |last| last.0);
    (
        before.get(&channel.id).copied().unwrap_or(0),
        since.saturating_sub(channel.id.0),
    )
}

impl Seen {
    pub fn nothing() -> Self {
        Self {
            began: Instant::now(),
            found: Arc::default(),
            is_done: watch::channel(true).1,
        }
    }

    pub async fn wait(&mut self) {
        let done = self.is_done.wait_for(|is_done| *is_done);
        tokio::time::timeout_at(self.began + WAITS, done).await.ok();
    }

    /// Messages and private threads of a channel, and whether one of them is still being counted.
    pub fn of(&self, channel: &Channel) -> (Option<u64>, Option<u64>, bool) {
        let is_done = *self.is_done.borrow();
        let found = self.found.lock().expect("nothing panics under this lock");
        let messages = found.messages.get(&channel.id);
        let private = found.private.get(&channel.id);
        let is_missing = messages.is_none() || has_private(channel) && private.is_none();
        (
            messages.copied().flatten(),
            private.copied().flatten(),
            has_messages(channel) && !is_done && is_missing,
        )
    }
}

async fn messages(source: &Arc<dyn Source>, channels: &[Channel], found: &Mutex<Found>) {
    let ids: Vec<Snowflake> = channels.iter().map(|channel| channel.id).collect();
    let counts = futures_util::stream::iter(ids).map(|id| async move {
        let count = source.count(id.0, (None, None)).await;
        (id, count.ok().flatten())
    });
    let mut counts = counts.buffer_unordered(AT_ONCE);
    while let Some((id, count)) = counts.next().await {
        let mut found = found.lock().expect("nothing panics under this lock");
        found.messages.insert(id, count);
    }
}

async fn private_threads(source: &Arc<dyn Source>, channels: &[Channel], found: &Mutex<Found>) {
    let Ok(active) = source.active_threads().await else {
        return;
    };
    let mut open: HashMap<Snowflake, u64> = HashMap::new();
    for thread in active.iter().filter_map(Channel::read) {
        if let Some(parent) = thread.parent.filter(|_| thread.is_private) {
            *open.entry(parent).or_default() += 1;
        }
    }
    let holders = channels.iter().filter(|channel| has_private(channel));
    let holders: Vec<_> = holders
        .map(|channel| (channel.id, open.get(&channel.id).copied().unwrap_or(0)))
        .collect();
    let counts = futures_util::stream::iter(holders).map(|(id, open)| async move {
        let archived = archived(source, id).await;
        (id, archived.ok().map(|count| open + count))
    });
    let mut counts = counts.buffer_unordered(AT_ONCE);
    while let Some((id, count)) = counts.next().await {
        let mut found = found.lock().expect("nothing panics under this lock");
        found.private.insert(id, count);
    }
}

/// Past the number that has a place here nobody needs to know how many more.
async fn archived(source: &Arc<dyn Source>, channel: Snowflake) -> Result<u64, ReadError> {
    let mut count = 0;
    let mut before = None;
    while count <= MOST as u64 {
        let page = source.archived_threads(channel.0, true, before.clone());
        let page = page.await?;
        count += page.threads.len() as u64;
        let last = page.threads.last().and_then(Channel::read);
        let last = last.and_then(|thread| thread.archived_at);
        if !page.has_more || last.is_none() || last == before {
            break;
        }
        before = last;
    }
    Ok(count)
}

#[cfg(test)]
mod tests {
    use serde_json::json;

    use super::*;

    #[test]
    fn the_channels_that_hold_the_most_are_counted_first() {
        let channel = |id: u64, last: u64| {
            let raw = json!({ "id": id.to_string(), "type": 0, "name": "a", "last_message_id": last.to_string() });
            Channel::read(&raw).unwrap()
        };
        let mut channels = [
            channel(1, 2),
            channel(3, 900),
            channel(4, 50),
            channel(5, 6),
        ];
        // An earlier copy knew one of them.
        let before = HashMap::from([(Snowflake(5), 7000)]);
        channels.sort_by_key(|channel| std::cmp::Reverse(guess(channel, &before)));
        assert_eq!(channels.map(|channel| channel.id.0), [5, 3, 4, 1]);
    }
}
