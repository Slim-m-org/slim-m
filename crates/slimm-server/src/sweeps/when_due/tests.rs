// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A sleeping sweep runs on the ticks it ran on before, and on no others.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::time::Instant;

use super::{LONGEST_SLEEP, NOTHING_TO_DO_SLEEP, Ticks, spawn_when_due, spawn_while_busy};
use crate::alarm::Alarm;

const EVERY: Duration = Duration::from_secs(2);

#[derive(Clone)]
struct Passes {
    start: Instant,
    at: Arc<Mutex<Vec<Duration>>>,
}

impl Passes {
    fn new() -> Self {
        Self {
            start: Instant::now(),
            at: Arc::default(),
        }
    }

    fn note(&self) -> std::future::Ready<()> {
        self.at.lock().unwrap().push(self.start.elapsed());
        std::future::ready(())
    }

    fn seconds(&self) -> Vec<u64> {
        let at = self.at.lock().unwrap();
        at.iter().map(Duration::as_secs).collect()
    }
}

async fn sleep_to(passes: &Passes, millis: u64) {
    tokio::time::sleep_until(passes.start + Duration::from_millis(millis)).await;
}

#[tokio::test(start_paused = true)]
async fn an_idle_sweep_runs_no_pass_and_wakes_on_the_old_ticks() {
    let (passes, busy, alarm) = (
        Passes::new(),
        Arc::new(AtomicBool::new(false)),
        Alarm::default(),
    );
    let (noted, looked) = (passes.clone(), busy.clone());
    spawn_while_busy(
        EVERY,
        alarm.clone(),
        move || looked.load(Ordering::SeqCst),
        move || noted.note(),
    );
    sleep_to(&passes, 301_000).await;
    assert_eq!(passes.seconds(), Vec::<u64>::new());

    busy.store(true, Ordering::SeqCst);
    alarm.ring();
    sleep_to(&passes, 307_000).await;
    assert_eq!(passes.seconds(), [302, 304, 306]);

    busy.store(false, Ordering::SeqCst);
    sleep_to(&passes, 400_000).await;
    assert_eq!(passes.seconds(), [302, 304, 306, 308]);
}

#[tokio::test(start_paused = true)]
async fn alarms_that_keep_ringing_do_not_put_a_pass_off() {
    let (passes, alarm) = (Passes::new(), Alarm::default());
    let noted = passes.clone();
    spawn_while_busy(EVERY, alarm.clone(), || true, move || noted.note());
    for half_second in 1..=10 {
        sleep_to(&passes, half_second * 500).await;
        alarm.ring();
    }
    sleep_to(&passes, 6_500).await;
    assert_eq!(passes.seconds(), [2, 4, 6]);
}

#[tokio::test(start_paused = true)]
async fn work_due_later_is_slept_until_and_sooner_work_moves_it() {
    let (passes, alarm) = (Passes::new(), Alarm::default());
    let due = Arc::new(Mutex::new(Some(Duration::from_secs(41))));
    let (noted, looked) = (passes.clone(), due.clone());
    let passed = due.clone();
    spawn_when_due(
        Ticks::after(EVERY, EVERY),
        alarm.clone(),
        move || std::future::ready(*looked.lock().unwrap()),
        move || {
            *passed.lock().unwrap() = None;
            noted.note()
        },
    );
    sleep_to(&passes, 10_000).await;
    assert_eq!(passes.seconds(), Vec::<u64>::new());
    *due.lock().unwrap() = Some(Duration::from_millis(500));
    alarm.ring();
    sleep_to(&passes, 60_000).await;
    assert_eq!(passes.seconds(), [12]);
}

#[tokio::test(start_paused = true)]
async fn work_far_off_is_looked_at_again_in_case_the_clock_jumped() {
    let passes = Passes::new();
    let noted = passes.clone();
    let far = Duration::from_secs(3600);
    spawn_when_due(
        Ticks::after(EVERY, EVERY),
        Alarm::default(),
        move || std::future::ready(Some(far)),
        move || noted.note(),
    );
    sleep_to(&passes, LONGEST_SLEEP.as_millis() as u64 + 1_000).await;
    assert_eq!(passes.seconds(), [LONGEST_SLEEP.as_secs()]);
}

#[tokio::test(start_paused = true)]
async fn work_nobody_rang_for_is_found_by_the_slow_look() {
    let (passes, busy) = (Passes::new(), Arc::new(AtomicBool::new(false)));
    let (noted, looked) = (passes.clone(), busy.clone());
    spawn_while_busy(
        EVERY,
        Alarm::default(),
        move || looked.load(Ordering::SeqCst),
        move || noted.note(),
    );
    sleep_to(&passes, 1_000).await;
    busy.store(true, Ordering::SeqCst);
    let slow = NOTHING_TO_DO_SLEEP.as_secs();
    sleep_to(&passes, slow * 1_000 + 3_000).await;
    assert_eq!(passes.seconds(), [slow, slow + 2]);
}

#[tokio::test(start_paused = true)]
async fn work_added_while_a_pass_runs_is_met_on_the_next_tick() {
    let (passes, alarm) = (Passes::new(), Alarm::default());
    let due = Arc::new(Mutex::new(Some(Duration::ZERO)));
    let (noted, looked) = (passes.clone(), due.clone());
    spawn_when_due(
        Ticks::after(EVERY, EVERY),
        alarm.clone(),
        move || std::future::ready(*looked.lock().unwrap()),
        move || {
            let noted = noted.clone();
            async move {
                noted.note().await;
                tokio::time::sleep(Duration::from_millis(500)).await;
            }
        },
    );
    sleep_to(&passes, 2_100).await;
    *due.lock().unwrap() = None;
    sleep_to(&passes, 2_300).await;
    *due.lock().unwrap() = Some(Duration::ZERO);
    alarm.ring();
    sleep_to(&passes, 5_000).await;
    assert_eq!(passes.seconds(), [2, 4]);
}

#[tokio::test(start_paused = true)]
async fn a_look_that_fails_is_tried_on_every_tick() {
    let passes = Passes::new();
    let noted = passes.clone();
    let broken = || std::future::ready(super::due_at(Err(anyhow::anyhow!("away"))));
    spawn_when_due(
        Ticks::after(EVERY, EVERY),
        Alarm::default(),
        broken,
        move || noted.note(),
    );
    sleep_to(&passes, 6_500).await;
    assert_eq!(passes.seconds(), [2, 4, 6]);
}
