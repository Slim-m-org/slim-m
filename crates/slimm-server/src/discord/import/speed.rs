// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How fast files come, and how long the rest of them takes at that speed.

use std::collections::VecDeque;
use std::time::Duration;

use tokio::time::Instant;

/// What came longer ago says little about how fast it goes now.
const WINDOW: Duration = Duration::from_secs(10 * 60);
const STEP: Duration = Duration::from_secs(10);
/// A shorter look would promise a time from a handful of files.
const LEAST: Duration = Duration::from_secs(60);
const ENOUGH: i64 = 20;
/// After this long even a few files say how fast it goes.
const FEW_ARE_ENOUGH: Duration = Duration::from_secs(5 * 60);
/// Files that had all come so lately still count as keeping up with the messages.
const KEPT_UP: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Copy, PartialEq)]
pub(super) struct Speed {
    pub files: f64,
    pub bytes: f64,
}

/// Its times are of the meter's own clock.
struct Came {
    since: Duration,
    until: Duration,
    files: i64,
    bytes: i64,
}

/// The files of the last minutes, in steps, so that it stays small. Its clock stands still while
/// there is nothing to fetch: that would measure how many files the messages bring.
#[derive(Default)]
pub(super) struct Meter {
    came: VecDeque<Came>,
    worked: Duration,
    works_since: Option<Instant>,
    /// When it last had nothing left to fetch.
    rested: Option<Instant>,
}

impl Meter {
    /// There is a file to fetch.
    pub fn go_on(&mut self) {
        if self.works_since.is_none() {
            let now = Instant::now();
            self.works_since = Some(now);
            self.rested = self.rested.map(|_| now);
        }
    }

    /// Every file that is known of is here.
    pub fn rest(&mut self) {
        if let Some(since) = self.works_since.take() {
            self.worked += since.elapsed();
            self.rested = Some(Instant::now());
        }
    }

    /// How long there has been something to fetch without a rest.
    pub fn works_for(&self) -> Option<Duration> {
        self.works_since.map(|since| since.elapsed())
    }

    /// Whether files come as fast as the messages that bring them.
    pub fn keeps_up(&self) -> bool {
        let is_late = |at: Instant| self.works_since.is_some() && at.elapsed() >= KEPT_UP;
        self.rested.is_some_and(|at| !is_late(at))
    }

    fn clock(&self) -> Duration {
        self.worked + self.works_since.map_or(Duration::ZERO, |at| at.elapsed())
    }

    pub fn add(&mut self, files: i64, bytes: i64) {
        let now = self.clock();
        self.came.retain(|came| now - came.since < WINDOW);
        match self.came.back_mut() {
            Some(last) if now - last.since < STEP => {
                last.until = now;
                last.files += files;
                last.bytes += bytes;
            }
            _ => self.came.push_back(Came {
                since: now,
                until: now,
                files,
                bytes,
            }),
        }
    }

    /// In a second, from the end of the first step to now; a pause in between makes it slower.
    pub fn speed(&self) -> Option<Speed> {
        let now = self.clock();
        let mut lately = self.came.iter().filter(|came| now - came.since < WINDOW);
        // How long the first ones took before they were here is not known.
        let first = lately.next()?;
        let seconds = Some(now - first.until).filter(|took| *took >= LEAST)?;
        let (files, bytes) = lately.fold((0, 0), |(files, bytes), came| {
            (files + came.files, bytes + came.bytes)
        });
        let in_a_second = |count: i64| count as f64 / seconds.as_secs_f64();
        let says_enough = files >= ENOUGH || seconds >= FEW_ARE_ENOUGH;
        (files > 0 && says_enough).then(|| Speed {
            files: in_a_second(files),
            bytes: in_a_second(bytes),
        })
    }
}

/// What is known of the files that are not here yet.
pub(super) struct Rest {
    pub waiting: i64,
    /// All that the messages here have, whatever became of them.
    pub found: i64,
    pub messages: i64,
    pub messages_left: i64,
    /// How long those messages take.
    pub messages_seconds: i64,
    pub keeps_up: bool,
    /// How many bytes are taken at most, where not all files fit.
    pub room: Option<i64>,
}

impl Rest {
    /// Until the last file is here, with those of messages that are still to be read.
    pub fn seconds(&self, speed: Option<Speed>) -> Option<i64> {
        // What keeps up with the messages is here with them, however few files that are.
        let to_come = match self.keeps_up {
            true => 0.0,
            false => self.found as f64 / self.messages.max(1) as f64 * self.messages_left as f64,
        };
        let files = self.waiting as f64 + to_come;
        if files < 1.0 {
            return Some(self.messages_seconds);
        }
        let speed = speed?;
        let all = files / speed.files;
        let that_fit = self.room.filter(|_| speed.bytes > 0.0);
        let that_fit = that_fit.map_or(f64::INFINITY, |room| room as f64 / speed.bytes);
        Some((all.min(that_fit).ceil() as i64).max(self.messages_seconds))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn the_speed_is_that_of_the_last_minutes() {
        let mut meter = Meter::default();
        meter.go_on();
        assert_eq!(meter.speed(), None);
        meter.add(500, 5000);
        tokio::time::advance(STEP).await;
        meter.add(20, 200);
        tokio::time::advance(STEP * 4).await;
        assert_eq!(meter.speed(), None, "too short to say");
        tokio::time::advance(STEP).await;
        let speed = meter.speed().unwrap();
        assert_eq!((speed.files, speed.bytes), (20.0 / 60.0, 200.0 / 60.0));

        let mut steady = Meter::default();
        steady.go_on();
        for _ in 0..90 {
            steady.add(20, 200);
            tokio::time::advance(Duration::from_secs(1)).await;
        }
        let files = steady.speed().unwrap().files;
        assert!(
            (19.0..=21.0).contains(&files),
            "{files} after a minute and a half"
        );

        tokio::time::advance(STEP * 2).await;
        let files = meter.speed().unwrap().files;
        assert_eq!(files, 20.0 / 170.0, "nothing comes");
        tokio::time::advance(WINDOW).await;
        assert_eq!(meter.speed(), None);
        for _ in 0..500 {
            meter.add(5, 50);
            tokio::time::advance(STEP).await;
        }
        assert!(meter.came.len() <= 61, "{}", meter.came.len());
        let files = meter.speed().unwrap().files;
        assert!((0.45..=0.55).contains(&files), "{files}");
    }

    #[tokio::test(start_paused = true)]
    async fn a_handful_of_files_promises_no_time_for_some_minutes() {
        let mut meter = Meter::default();
        meter.go_on();
        meter.add(1, 10);
        tokio::time::advance(STEP).await;
        meter.add(4, 40);
        tokio::time::advance(FEW_ARE_ENOUGH - STEP * 2).await;
        assert_eq!(meter.speed(), None);
        tokio::time::advance(STEP).await;
        assert_eq!(meter.speed().unwrap().files, 4.0 / 300.0);
    }

    #[tokio::test(start_paused = true)]
    async fn files_that_keep_up_with_the_messages_are_not_slow() {
        let mut meter = Meter::default();
        assert!(!meter.keeps_up(), "nothing was fetched yet");
        let rest = |meter: &Meter, waiting| Rest {
            waiting,
            found: 615,
            messages: 200_000,
            messages_left: 100_000,
            messages_seconds: 720,
            keeps_up: meter.keeps_up(),
            room: None,
        };
        // Pictures for a minute, and then hours of channels with a file now and then.
        let fetch = async |meter: &mut Meter, files, took| {
            meter.go_on();
            tokio::time::advance(took).await;
            meter.add(files, 1000 * files);
            meter.rest();
        };
        for _ in 0..60 {
            fetch(&mut meter, 10, Duration::from_secs(1)).await;
        }
        for minute in 0..120 {
            tokio::time::advance(Duration::from_secs(60)).await;
            fetch(&mut meter, 1, Duration::from_millis(500)).await;
            let seconds = rest(&meter, 0).seconds(meter.speed());
            assert_eq!(seconds, Some(720), "minute {minute}");
        }
        meter.go_on();
        let seconds = rest(&meter, 3).seconds(meter.speed());
        assert_eq!(seconds, Some(720), "a few on their way");

        // Then more come than can be fetched.
        let speed = meter.speed().unwrap().files;
        assert!((4.0..=11.0).contains(&speed), "{speed}");
        assert!(rest(&meter, 60_000).seconds(meter.speed()) > Some(5000));
        for _ in 0..60 {
            assert!(meter.keeps_up());
            tokio::time::advance(Duration::from_secs(1)).await;
            meter.add(10, 10_000);
        }
        assert!(!meter.keeps_up());
    }

    #[test]
    fn files_that_no_message_brought_yet_count_as_well() {
        let speed = Some(Speed {
            files: 2.0,
            bytes: 100.0,
        });
        let rest = Rest {
            waiting: 16_000,
            found: 20_000,
            messages: 200_000,
            messages_left: 100_000,
            messages_seconds: 720,
            keeps_up: false,
            room: None,
        };
        assert_eq!(rest.seconds(speed), Some(13_000));
        assert_eq!(rest.seconds(None), None);
        let full = Rest {
            room: Some(500_000),
            ..rest
        };
        assert_eq!(full.seconds(speed), Some(5000));
        let shut = Rest {
            room: Some(100),
            ..full
        };
        assert_eq!(shut.seconds(speed), Some(720), "the messages take longer");
        let none = Rest {
            waiting: 0,
            found: 0,
            ..shut
        };
        assert_eq!(none.seconds(None), Some(720));
    }
}
