// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A hard kill at any moment of falling asleep and of waking: what is due is known or found again,
//! and is done once.

use std::time::{Duration, Instant};

use serde_json::Value;

use super::HOUR_MS;
use super::rig::{Server, Space, now_ms, pause, wait_until};

const KILLS: u32 = 60;
const WAKES: u32 = 40;
/// Of a start, whose steps are fractions of a millisecond to a few milliseconds apart.
const STEP: Duration = Duration::from_micros(250);

#[tokio::test]
async fn a_kill_while_falling_asleep_loses_nothing() {
    let space = Space::new("slimm-sleep-kill").await;
    let closes = now_ms() + HOUR_MS;
    space.add_poll(closes).await;
    // Spread over the whole way and half of it again.
    let step = Server::time_to_sleep(&space) * 3 / 2 / KILLS;
    let (mut before, mut after) = (0, 0);
    for round in 0..KILLS {
        space.leave_note();
        let mut server = space.start();
        let asked = server.ask_later("sleep");
        pause(step * round).await;
        server.kill();
        let answer = asked.join().unwrap();

        // Either the note is there and complete, or a supervisor sees a process that is gone without one.
        match std::fs::read(space.note()) {
            Ok(note) => {
                after += 1;
                let note: Value = serde_json::from_slice(&note).expect("a whole note");
                assert_eq!(note["next_due_at"], closes, "round {round}");
            }
            Err(_) => {
                before += 1;
                assert_ne!(answer["sleep"], true, "round {round}: yes before the note");
            }
        }
        assert!(space.is_whole().await, "round {round}");
    }
    println!("killed before the note {before}, after it {after}");
    assert!(before > 0 && after > 0, "before {before}, after {after}");
    assert_eq!(space.ends_told().await, 0);
}

/// From the first moment of the process on, long before it answers anybody.
#[tokio::test]
async fn a_kill_while_waking_leaves_the_due_thing_to_the_next_start() {
    let space = Space::new("slimm-sleep-kill-start").await;
    space.add_poll(now_ms() + HOUR_MS).await;
    space.leave_note();
    let begun = Instant::now();
    space.start().kill();
    // Grows to the slowest start seen to do the due thing, so that the kills reach past it on any machine.
    let mut took = begun.elapsed();
    let (mut before, mut after) = (0, 0);
    for round in 0..WAKES {
        space.owe_the_end_again(now_ms() - 1000).await;
        space.leave_note();
        // Closer together at the beginning, where the most happens.
        let mut server = space.start_unready();
        pause(took * round * round / (WAKES * WAKES)).await;
        server.kill();
        assert!(space.is_whole().await, "round {round}");
        match space.ends_told().await {
            0 => before += 1,
            _ => after += 1,
        }

        // With a note, since a start after a crash gives bots a minute to come back first.
        space.leave_note();
        let mut server = space.start_unready();
        let begun = Instant::now();
        while space.ends_told().await == 0 {
            assert!(begun.elapsed() < Duration::from_secs(60), "round {round}");
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        took = took.max(begun.elapsed() * 3 / 2);
        server.kill();
    }
    println!("killed before it was done {before}, after it {after}");
    assert!(before > 0 && after > 0, "before {before}, after {after}");
}

#[tokio::test]
async fn a_kill_after_the_wake_does_the_due_thing_once() {
    let space = Space::new("slimm-sleep-kill-wake").await;
    space.add_poll(now_ms() - 1000).await;
    for round in 0..20 {
        space.leave_note();
        let mut server = space.start();
        pause(STEP * round).await;
        server.kill();
        assert!(space.is_whole().await, "round {round}");
    }
    let mut server = space.start();
    wait_until("the end of the poll is told", || {
        server.ask("status")["next_due_at"] == Value::Null
    });
    server.kill();
    assert_eq!(space.ends_told().await, 1);
}
