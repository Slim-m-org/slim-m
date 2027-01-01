// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a sync asks of a server that ends while nobody needs it (docs/internals.md, "Sleeping
//! between visits").

use std::sync::atomic::Ordering;
use std::time::{Duration, Instant};

use super::Links;
use super::job::Job;
use crate::state::AppState;
use crate::store::discord_link::LinkState;

/// What a gap left behind is read this long with nobody here; the rest waits for the next time.
const READS_ON_FOR: Duration = Duration::from_secs(2 * 60);
/// How long the gate may take to hear how far this Space came.
const FAREWELL: Duration = Duration::from_secs(2);

impl Links {
    /// Whether something of the sync would be lost or late if this server ended now. With a bot of
    /// its own nobody wakes the Space when something happens there, so it stays.
    pub async fn keeps_awake(&self, state: &AppState) -> anyhow::Result<bool> {
        let link = state.store.latest_discord_link().await?;
        let Some(link) = link.filter(|link| link.state != LinkState::Ended) else {
            return Ok(false);
        };
        if !link.is_hosted {
            return Ok(link.state == LinkState::Running || self.has_a_code().await);
        }
        let Some(job) = self.job().await else {
            return Ok(false);
        };
        Ok(is_at_work(&job) || state.store.discord_backlog().await?.messages > 0)
    }

    /// Whether an owner on Discord can still type a code that this process holds.
    async fn has_a_code(&self) -> bool {
        let live = self.0.live.lock().await;
        let code = live.as_ref().and_then(|live| live.code.as_ref());
        code.is_some_and(|(_, until)| *until > Instant::now())
    }

    /// The last thing before this process ends for a while: the gate hears how far it came, and
    /// nothing begins any more.
    pub async fn fall_asleep(&self) {
        let reader = {
            let mut live = self.0.live.lock().await;
            self.0.is_halted.store(true, Ordering::Relaxed);
            let hosted = live.take().filter(|live| {
                let job = live.job.as_ref();
                job.is_some_and(|job| job.is_hosted)
            });
            hosted.map(|live| live.reader.clone())
        };
        if let Some(reader) = reader
            && !reader.leave(FAREWELL).await
        {
            tracing::warn!("the gate did not hear how far the sync came");
        }
    }
}

fn is_at_work(job: &Job) -> bool {
    if !*job.live.borrow() {
        let since = *job.fresh_at.lock().expect("nothing panics under this lock");
        return since.elapsed() < READS_ON_FOR;
    }
    job.is_hearing.load(Ordering::Relaxed)
        || job.is_busy()
        || job.hand.fetches_for().is_some_and(|it| it < READS_ON_FOR)
}
