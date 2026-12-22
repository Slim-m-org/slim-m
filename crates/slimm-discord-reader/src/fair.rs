// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One bot's requests per second, handed out in turn to the moves that run at
//! once, and inside a move to its largest channel first.

use std::cmp::Reverse;
use std::collections::{BinaryHeap, HashMap, VecDeque};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::{Notify, oneshot};
use tokio::time::Instant;

/// Who asks: the move, and how much hangs on this request.
#[derive(Debug, Clone, Copy)]
pub struct Lane {
    pub moving: u64,
    pub weight: u64,
}

struct Waiting {
    weight: u64,
    turn: Reverse<u64>,
    go: oneshot::Sender<()>,
}

impl PartialEq for Waiting {
    fn eq(&self, other: &Self) -> bool {
        (self.weight, self.turn) == (other.weight, other.turn)
    }
}
impl Eq for Waiting {}
impl PartialOrd for Waiting {
    fn partial_cmp(&self, other: &Self) -> Option<std::cmp::Ordering> {
        Some(self.cmp(other))
    }
}
impl Ord for Waiting {
    fn cmp(&self, other: &Self) -> std::cmp::Ordering {
        (self.weight, self.turn).cmp(&(other.weight, other.turn))
    }
}

#[derive(Default)]
struct Queues {
    of: HashMap<u64, BinaryHeap<Waiting>>,
    rotation: VecDeque<u64>,
    turns: u64,
    not_before: Option<Instant>,
}

impl Queues {
    /// The next move's heaviest request; the move goes to the back of the line.
    fn next(&mut self) -> Option<oneshot::Sender<()>> {
        let moving = self.rotation.pop_front()?;
        let queue = self.of.get_mut(&moving)?;
        let next = queue.pop();
        if queue.is_empty() {
            self.of.remove(&moving);
        } else {
            self.rotation.push_back(moving);
        }
        next.map(|w| w.go)
    }
}

pub struct Fair {
    queues: Arc<Mutex<Queues>>,
    wake: Arc<Notify>,
    task: tokio::task::JoinHandle<()>,
}

impl Fair {
    /// Lets one request go every `1 / per_second`.
    pub fn new(per_second: u32) -> Self {
        let queues = Arc::new(Mutex::new(Queues::default()));
        let wake = Arc::new(Notify::new());
        let gap = Duration::from_secs(1) / per_second.max(1);
        let task = tokio::spawn(hand_out(queues.clone(), wake.clone(), gap));
        Self { queues, wake, task }
    }

    pub async fn turn(&self, lane: Lane) {
        let (go, gone) = oneshot::channel();
        {
            let mut queues = self.queues.lock().expect("nothing panics under this lock");
            queues.turns += 1;
            let turn = Reverse(queues.turns);
            if !queues.of.contains_key(&lane.moving) {
                queues.rotation.push_back(lane.moving);
            }
            let waiting = Waiting {
                weight: lane.weight,
                turn,
                go,
            };
            queues.of.entry(lane.moving).or_default().push(waiting);
        }
        self.wake.notify_one();
        let _ = gone.await;
    }

    /// Discord said the bot as a whole has to wait.
    pub fn hold(&self, wait: Duration) {
        let mut queues = self.queues.lock().expect("nothing panics under this lock");
        let until = Instant::now() + wait;
        queues.not_before = Some(queues.not_before.map_or(until, |at| at.max(until)));
    }
}

impl Drop for Fair {
    fn drop(&mut self) {
        self.task.abort();
    }
}

async fn hand_out(queues: Arc<Mutex<Queues>>, wake: Arc<Notify>, gap: Duration) {
    let mut at = Instant::now();
    loop {
        tokio::time::sleep_until(at).await;
        let (next, held) = {
            let mut queues = queues.lock().expect("nothing panics under this lock");
            match queues
                .not_before
                .take()
                .filter(|until| *until > Instant::now())
            {
                Some(until) => (None, Some(until)),
                None => (queues.next(), None),
            }
        };
        match (next, held) {
            (_, Some(until)) => at = until,
            // One that stopped waiting costs no time.
            (Some(go), _) => {
                if go.send(()).is_ok() {
                    at = Instant::now() + gap;
                }
            }
            (None, None) => wake.notified().await,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn moves_take_turns_and_the_heaviest_channel_goes_first() {
        let fair = Arc::new(Fair::new(50));
        fair.hold(Duration::from_millis(100));
        let order = Arc::new(Mutex::new(Vec::new()));
        let mut asked = Vec::new();
        for (moving, weight) in [(1, 5), (1, 9), (1, 7), (2, 1)] {
            let (fair, order) = (fair.clone(), order.clone());
            asked.push(tokio::spawn(async move {
                fair.turn(Lane { moving, weight }).await;
                order.lock().unwrap().push((moving, weight));
            }));
            tokio::task::yield_now().await;
        }
        for one in asked {
            one.await.unwrap();
        }
        assert_eq!(*order.lock().unwrap(), [(1, 9), (2, 1), (1, 7), (1, 5)]);
    }

    #[tokio::test(start_paused = true)]
    async fn no_more_than_the_rate_goes_out() {
        let fair = Fair::new(50);
        let start = Instant::now();
        for _ in 0..100 {
            fair.turn(Lane {
                moving: 1,
                weight: 0,
            })
            .await;
        }
        assert!(start.elapsed() >= Duration::from_millis(1950));
    }
}
