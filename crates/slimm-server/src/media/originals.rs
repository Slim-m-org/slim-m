// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The files and limits around photo compression: the original kept beside a
//! compressed attachment, and the budget that bounds concurrent compressions.

use tokio::sync::OwnedSemaphorePermit;

use super::Media;
use super::memory_budget::MemoryBudget;

/// Appended to an attachment's name for the original kept beside it.
pub const ORIGINAL_SUFFIX: &str = ".orig";
/// Appended to an attachment's name for the smaller file that took its place (decision 0180).
pub const SMALL_SUFFIX: &str = ".small";

impl Media {
    /// Reserves room to compress a file whose peak memory is estimated at `estimate` bytes.
    pub async fn admit_memory(&self, estimate: u64) -> Option<OwnedSemaphorePermit> {
        self.memory.admit(estimate).await
    }

    /// Whether a job of `estimate` bytes could ever be admitted, however long it waits.
    pub fn memory_fits(&self, estimate: u64) -> bool {
        self.memory.can_ever_admit(estimate)
    }

    /// Replaces the compression memory budget, so a test can shrink it.
    pub fn with_memory_budget(mut self, budget: MemoryBudget) -> Self {
        self.memory = budget.clone();
        self.previews.use_budget(budget);
        self
    }
}
