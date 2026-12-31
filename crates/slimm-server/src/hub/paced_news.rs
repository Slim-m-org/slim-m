// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling now and then of changes that come in bursts and make everybody who hears of one load
//! again: a bot puts up hundreds of emoji one by one when it first starts, an admin deletes as
//! many, and several people claim copied messages at once.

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
struct Pace(Arc<Mutex<Told>>);

/// Each kind of news is paced on its own, so one never delays another.
#[derive(Clone, Default)]
pub(super) struct PacedNews {
    space_emoji: Pace,
    bot_emoji: Pace,
    imported_people: Pace,
    imported_pictures: Pace,
}

impl Pace {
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
    pub fn emoji_changed(&self, in_space: bool) {
        let news = &self.paced_news;
        let pace = if in_space {
            &news.space_emoji
        } else {
            &news.bot_emoji
        };
        self.tell_paced(pace, move || Event::EmojiChanged { in_space });
    }

    /// The names or the authorship of copied people changed, for more than can be told one by one.
    pub fn imported_people_changed(&self) {
        self.tell_paced(&self.paced_news.imported_people, || {
            Event::ImportedPeopleChanged
        });
    }

    /// Copied people and posts have their pictures now. Paced apart, so that a hidden name never waits for it.
    pub fn imported_pictures_changed(&self) {
        self.tell_paced(&self.paced_news.imported_pictures, || {
            Event::ImportedPeopleChanged
        });
    }

    /// The first change is told of at once, and those of the next seconds together after them.
    fn tell_paced(&self, pace: &Pace, event: impl Fn() -> Event + Send + 'static) {
        let now = Instant::now();
        let Some(at) = pace.when(now) else {
            return;
        };
        if at == now {
            self.publish(event());
            return;
        }
        let (hub, pace) = (self.clone(), pace.clone());
        crate::sleep::work::spawn("news", async move {
            tokio::time::sleep_until(at).await;
            // First, so that a change stored after this is told of again.
            pace.is_due();
            hub.publish(event());
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn many_changes_are_told_of_twice_in_a_pause() {
        let (news, start) = (Pace::default(), Instant::now());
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
