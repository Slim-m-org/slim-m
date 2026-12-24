// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Installs and enables run one at a time; admin actions are rare, so all modules share one turn.

use std::sync::Arc;
use std::time::Duration;

use tokio::sync::{Mutex, MutexGuard};

use super::ApiError;

const LONGEST_WAIT: Duration = Duration::from_secs(10);

#[derive(Clone, Default)]
pub(super) struct Changes(Arc<Mutex<()>>);

impl Changes {
    /// Refused, with nothing stored yet, when another change takes too long.
    pub(super) async fn turn(&self) -> Result<MutexGuard<'_, ()>, ApiError> {
        let turn = tokio::time::timeout(LONGEST_WAIT, self.0.lock()).await;
        turn.map_err(|_| {
            ApiError::Conflict("another module is being changed; try again in a moment")
        })
    }

    /// As [`Self::turn`], but switching off goes on without one: it checks nothing that another
    /// change could overturn, and must always be possible.
    pub(super) async fn turn_to_switch(
        &self,
        enabled: bool,
    ) -> Result<Option<MutexGuard<'_, ()>>, ApiError> {
        match self.turn().await {
            Err(_) if !enabled => Ok(None),
            turn => turn.map(Some),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test(start_paused = true)]
    async fn behind_a_long_change_only_switching_off_goes_on() {
        let changes = Changes::default();
        let long = changes.turn().await.ok().expect("nobody else is at it");
        let begun = tokio::time::Instant::now();
        let (install, enable, disable) = tokio::join!(
            changes.turn(),
            changes.turn_to_switch(true),
            changes.turn_to_switch(false),
        );
        assert_eq!(begun.elapsed(), LONGEST_WAIT);
        assert!(matches!(install, Err(ApiError::Conflict(_))));
        assert!(matches!(enable, Err(ApiError::Conflict(_))));
        assert!(matches!(disable, Ok(None)));

        drop(long);
        assert!(matches!(changes.turn_to_switch(false).await, Ok(Some(_))));
        assert!(changes.turn().await.is_ok());
    }
}
