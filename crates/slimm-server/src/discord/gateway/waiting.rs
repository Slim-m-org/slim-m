// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Calls of a bot whose answer waits for their own event; see "The answer after its event" in
//! docs/discord-compat/design.md.

use std::collections::VecDeque;
use std::time::Duration;

use tokio::sync::oneshot;

use super::line::Line;
use super::registry::Sessions;
use super::session::Order;
use crate::ids::UserId;

/// The longest an answer waits for a connection that is behind.
const MOST: Duration = Duration::from_millis(100);

/// How many places of a session's orders stay free of questions. What ends or moves a session is
/// dropped when they are full, and no answer is worth that.
const KEPT_ORDERS: usize = 8;

/// Who waits on one session, in the order they asked.
#[derive(Default)]
pub(super) struct Waiting {
    /// How many events the session took off the hub.
    pub(super) taken: u64,
    /// Each with the count of events that has to be reached.
    asked: VecDeque<(u64, oneshot::Sender<()>)>,
}

impl Waiting {
    /// `ahead` events are published and not taken yet.
    pub(super) fn add(&mut self, ahead: usize, asked: oneshot::Sender<()>) {
        self.asked.push_back((self.taken + ahead as u64, asked));
    }

    /// Sends word after the frames of the events that are done with.
    pub(super) fn tell(&mut self, line: &Line) {
        while let Some((_, asked)) = self.asked.pop_front_if(|(until, _)| *until <= self.taken) {
            line.when_reached(asked);
        }
    }
}

impl Sessions {
    /// Returns once every event published so far is on `bot`'s own connections, or soon after
    /// if one is slow; at once for a bot that has none.
    pub(crate) async fn caught_up(&self, bot: UserId) {
        let asked = self.of(bot).into_iter().filter_map(|session| {
            if session.capacity() <= KEPT_ORDERS {
                return None;
            }
            let (asked, reached) = oneshot::channel();
            session.try_send(Order::CatchUp(asked)).ok()?;
            Some(reached)
        });
        let all = futures_util::future::join_all(asked.collect::<Vec<_>>());
        let _ = tokio::time::timeout(MOST, all).await;
    }
}

#[cfg(test)]
mod tests {
    use tokio::sync::mpsc;
    use tokio::time::Instant;

    use super::*;

    #[tokio::test(start_paused = true)]
    async fn nobody_waits_long_and_without_a_connection_not_at_all() {
        let (sessions, bot) = (Sessions::default(), UserId::generate());
        let start = Instant::now();
        sessions.caught_up(bot).await;
        assert_eq!(start.elapsed(), Duration::ZERO);

        // A session that never gets to it.
        let (orders, mut stuck) = mpsc::channel(KEPT_ORDERS + 1);
        sessions.add("a".into(), (bot, [0, 1]), orders).unwrap();
        sessions.caught_up(UserId::generate()).await;
        assert_eq!(start.elapsed(), Duration::ZERO, "another bot's");
        sessions.caught_up(bot).await;
        assert!((MOST..MOST * 2).contains(&start.elapsed()));

        // One whose bot is away drops the question.
        assert!(stuck.recv().await.is_some());
        let asked = Instant::now();
        let away = async { drop(stuck.recv().await) };
        tokio::join!(sessions.caught_up(bot), away);
        assert_eq!(asked.elapsed(), Duration::ZERO);
    }

    #[tokio::test(start_paused = true)]
    async fn many_questions_leave_room_for_the_order_to_end() {
        let (sessions, bot) = (Sessions::default(), UserId::generate());
        let (orders, _inbox) = mpsc::channel(KEPT_ORDERS + 4);
        sessions
            .add("a".into(), (bot, [0, 1]), orders.clone())
            .unwrap();
        futures_util::future::join_all((0..30).map(|_| sessions.caught_up(bot))).await;
        assert_eq!(orders.capacity(), KEPT_ORDERS);
        assert!(orders.try_send(Order::End).is_ok());
    }
}
