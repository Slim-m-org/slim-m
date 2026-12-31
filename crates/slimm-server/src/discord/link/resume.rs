// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Going on after this process was restarted, or after something went wrong.

use std::sync::atomic::Ordering;
use std::time::Duration;

use super::{Links, Refusal};
use crate::state::AppState;
use crate::store::discord_link::{Link, LinkState};

const FIRST_WAIT: Duration = Duration::from_secs(2);
const LONGEST_WAIT: Duration = Duration::from_secs(60);
/// A link that ran this long was fine, and what stopped it is something new.
const RAN_WELL: Duration = Duration::from_secs(5 * 60);
/// Discord lets a bot sign in a thousand times a day, so one that stops at once for the same
/// reason again and again must not use them up.
const LONGEST_REST: Duration = Duration::from_secs(10 * 60);

/// A link that ran goes on, a resting one listens for its end, and one that ended loses the
/// webhooks it could not delete then.
pub fn spawn_resume(state: AppState) {
    crate::blocking::detached(async move {
        let links = state.discord_links.clone();
        let mut wait = FIRST_WAIT;
        loop {
            match links.go_on(&state).await {
                Ok(()) | Err(Refusal::Conflict(_)) => return,
                Err(Refusal::NotOwner) => return,
                Err(Refusal::Discord(why)) => tracing::warn!(why, "the Discord link waits"),
                Err(Refusal::Read(why)) => tracing::warn!(%why, "the Discord link waits"),
                Err(Refusal::Host(why)) => tracing::warn!(?why, "the Discord link waits"),
                Err(Refusal::Internal(err)) => {
                    tracing::error!(error = %err, "the Discord link could not go on");
                }
            }
            tokio::time::sleep(wait).await;
            wait = (wait * 2).min(LONGEST_WAIT);
        }
    });
}

/// How long a link rests after it stopped so often in a row.
fn rest(stops: u32) -> Duration {
    match stops {
        0 | 1 => Duration::ZERO,
        more => (FIRST_WAIT * (1 << (more - 2).min(16))).min(LONGEST_REST),
    }
}

impl Links {
    /// It stopped by itself after `ran`: how long nobody tries it again.
    pub(super) fn rest_after(&self, ran: Duration) -> Duration {
        let stops = &self.0.quick_stops;
        if ran >= RAN_WELL {
            stops.store(0, Ordering::Relaxed);
        }
        rest(stops.fetch_add(1, Ordering::Relaxed) + 1)
    }

    async fn go_on(&self, state: &AppState) -> Result<(), Refusal> {
        let Some(link) = state.store.latest_discord_link().await? else {
            return Ok(());
        };
        match link.state {
            LinkState::Ended => self.clear_up(state, &link).await,
            _ if link.is_hosted => self.go_on_hosted(state, &link).await,
            LinkState::Running => self.start(state).await.map(drop),
            // It begins by itself, and this process or the one before did not get to it.
            LinkState::Ready if !self.0.config.carries_all => self.start(state).await.map(drop),
            LinkState::Ready | LinkState::Paused => {
                let mut live = self.0.live.lock().await;
                self.may_begin()?;
                if live.is_none() {
                    *live = Some(self.wake(state, &link).await?);
                }
                Ok(())
            }
            // Its code is gone with the process, and the next one signs the bot in.
            LinkState::Waiting => Ok(()),
        }
    }

    async fn clear_up(&self, state: &AppState, link: &Link) -> Result<(), Refusal> {
        self.remove_hooks(state).await?;
        match !link.owes_end || self.tell_the_end(state, link).await {
            true => Ok(()),
            false => Err(Refusal::Host(crate::host_line::Refused::Away)),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_link_that_stops_again_and_again_is_tried_less_and_less() {
        assert_eq!(rest(1), Duration::ZERO);
        let all: Vec<_> = (2..30).map(rest).collect();
        assert_eq!(all[0], FIRST_WAIT);
        assert!(all.is_sorted());
        assert_eq!(rest(u32::MAX), LONGEST_REST);
        // Four hours of it take far fewer sign-ins than Discord allows in a day.
        let mut spent = Duration::ZERO;
        let tries = all.iter().take_while(|rest| {
            spent += **rest;
            spent < Duration::from_secs(4 * 60 * 60)
        });
        assert!(tries.count() < 40);
    }
}
