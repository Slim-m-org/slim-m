// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When the numbers that bots know things by change, and when a session has to start anew
//! because of it.
//!
//! A bot learns the server's number and everybody's when its session starts, and nothing in
//! Discord's gateway says that one of them is another now. So the session ends and the bot
//! begins a new one, which its library does by itself.

use std::sync::atomic::Ordering;
use std::time::Duration;

use tokio::sync::watch;
use tokio::time::Instant;

use super::Hub;

/// Whose number changed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Renumbered {
    /// The server's own, at its first copy. Nothing works for a bot that has the old one.
    Server,
    /// A person's, who linked their Discord account. New messages carry the new number anyway.
    Person,
}

/// How long the changes of people are gathered. On the day a server moves many link their
/// accounts, and a start is not cheap for a large bot.
const GATHER: Duration = Duration::from_secs(10 * 60);
/// Then the sessions start anew spread over this time, and not all in one moment.
const SPREAD_MS: u64 = 2 * 60 * 1000;

/// Up to [`SPREAD_MS`], another one for every session.
fn spread() -> Duration {
    let random = uuid::Uuid::now_v7().as_u128() as u64 & 0xFFFF_FFFF;
    Duration::from_millis(random % SPREAD_MS)
}

#[derive(Clone, Copy, Default)]
struct Counts {
    server: u64,
    people: u64,
}

#[derive(Clone, Default)]
pub(super) struct Renumbering(watch::Sender<Counts>);

/// One session's view of it, from the moment it was made.
pub struct Outdated {
    counts: watch::Receiver<Counts>,
    server: u64,
    /// When the first person changed that the session has not started anew for.
    since: Option<Instant>,
    /// How long after that.
    wait: Duration,
}

impl Hub {
    /// To be called once the change is committed and the store has forgotten the old number.
    pub(crate) fn renumbered(&self, what: Renumbered) {
        // The list of channels that sessions share has the old numbers in it.
        self.places_epoch.fetch_add(1, Ordering::Release);
        self.renumbering.0.send_modify(|counts| match what {
            Renumbered::Server => counts.server += 1,
            Renumbered::Person => counts.people += 1,
        });
    }

    /// To be made before a session looks up its first number.
    pub(crate) fn watch_numbers(&self) -> Outdated {
        self.renumbering.watch()
    }
}

impl Renumbering {
    fn watch(&self) -> Outdated {
        let counts = self.0.subscribe();
        let server = counts.borrow().server;
        Outdated {
            counts,
            server,
            since: None,
            wait: GATHER + spread(),
        }
    }
}

impl Outdated {
    /// Ends when the session has to start anew. It may be dropped and asked again at any time.
    pub(crate) async fn passed(&mut self) {
        loop {
            let due = self.since.map(|since| since + self.wait);
            tokio::select! {
                changed = self.counts.changed() => {
                    if changed.is_err() {
                        return std::future::pending().await;
                    }
                    if self.counts.borrow_and_update().server != self.server {
                        return;
                    }
                    self.since.get_or_insert_with(Instant::now);
                }
                () = tokio::time::sleep_until(due.unwrap_or_else(Instant::now)), if due.is_some() => return,
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn is_quiet(outdated: &mut Outdated, seconds: u64) -> bool {
        let within = Duration::from_secs(seconds);
        tokio::time::timeout(within, outdated.passed())
            .await
            .is_err()
    }

    #[tokio::test(start_paused = true)]
    async fn the_servers_number_counts_at_once() {
        let hub = Hub::new();
        let mut before = hub.watch_numbers();
        assert!(is_quiet(&mut before, 3600).await);
        hub.renumbered(Renumbered::Server);
        // A change of a person right behind it hides nothing.
        hub.renumbered(Renumbered::Person);
        assert!(!is_quiet(&mut before, 1).await);
        assert!(is_quiet(&mut hub.watch_numbers(), 3600).await);
    }

    #[tokio::test(start_paused = true)]
    async fn people_are_gathered_and_do_not_put_it_off() {
        let hub = Hub::new();
        let mut session = hub.watch_numbers();
        for _ in 0..9 {
            hub.renumbered(Renumbered::Person);
            assert!(is_quiet(&mut session, 60).await);
        }
        hub.renumbered(Renumbered::Person);
        assert!(!is_quiet(&mut session, 61 + SPREAD_MS / 1000).await);
    }

    #[tokio::test(start_paused = true)]
    async fn the_sessions_do_not_all_start_anew_in_one_moment() {
        let hub = Hub::new();
        let mut sessions: Vec<Outdated> = (0..40).map(|_| hub.watch_numbers()).collect();
        hub.renumbered(Renumbered::Person);
        let begin = Instant::now();
        let starts = sessions.iter_mut().map(async |one| {
            one.passed().await;
            begin.elapsed()
        });
        let starts = futures_util::future::join_all(starts).await;
        let (first, last) = (starts.iter().min().unwrap(), starts.iter().max().unwrap());
        let spread = Duration::from_millis(SPREAD_MS);
        assert!(*first >= GATHER && *last <= GATHER + spread, "{starts:?}");
        assert!(*last - *first > spread / 4, "{starts:?}");
    }
}
