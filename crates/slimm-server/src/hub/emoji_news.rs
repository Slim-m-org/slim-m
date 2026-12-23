// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling of bots' emoji now and then. A bot puts up hundreds one by one when it first starts,
//! and everybody who hears of one loads the whole list.

use std::sync::{Arc, Mutex, PoisonError};
use std::time::Duration;

use tokio::time::Instant;

use super::{Event, Hub};

const PAUSE: Duration = Duration::from_secs(10);

#[derive(Default)]
struct Told {
    last: Option<Instant>,
    /// Another change is told of when the pause ends.
    is_waiting: bool,
}

#[derive(Clone, Default)]
pub(super) struct EmojiNews(Arc<Mutex<Told>>);

impl EmojiNews {
    /// When to tell of a change made now; `None` when that will be done anyway.
    fn when(&self, now: Instant) -> Option<Instant> {
        let mut told = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        if told.is_waiting {
            return None;
        }
        let at = told.last.map_or(now, |last| now.max(last + PAUSE));
        told.is_waiting = at > now;
        told.last = Some(at);
        Some(at)
    }

    fn is_due(&self) {
        let mut told = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        told.is_waiting = false;
    }
}

impl Hub {
    /// The first change is told of at once, and those of the next seconds together after them.
    pub fn bot_emoji_changed(&self) {
        let now = Instant::now();
        let Some(at) = self.emoji_news.when(now) else {
            return;
        };
        if at == now {
            self.publish(Event::EmojiChanged { in_space: false });
            return;
        }
        let hub = self.clone();
        tokio::spawn(async move {
            tokio::time::sleep_until(at).await;
            // First, so that a change stored after this is told of again.
            hub.emoji_news.is_due();
            hub.publish(Event::EmojiChanged { in_space: false });
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn many_changes_are_told_of_twice_in_a_pause() {
        let (news, start) = (EmojiNews::default(), Instant::now());
        let after = |seconds| start + Duration::from_secs(seconds);
        assert_eq!(news.when(start), Some(start));
        assert_eq!(news.when(after(2)), Some(after(10)));
        assert_eq!(news.when(after(3)), None);
        news.is_due();
        assert_eq!(news.when(after(11)), Some(after(20)));
        news.is_due();
        assert_eq!(news.when(after(60)), Some(after(60)));
    }
}
