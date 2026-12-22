// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Bytes promised to the deployment-wide ceiling but not yet in `attachments`.
//!
//! The ceiling check reads the stored total, so anything that has been agreed
//! to but not yet recorded has to be counted beside it or concurrent uploads
//! all pass the same stale number. Two kinds exist: an open resumable session
//! (it holds its declared size on disk until it completes or expires) and a
//! [`Reservation`] held across the gap between a final check and the row.

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

/// What every live [`Reservation`] holds: bytes that count, and those of them not on the volume yet.
///
/// The free-space floor is read off the volume, so it must be charged only the second figure.
#[derive(Debug, Default)]
pub(super) struct Held {
    stored: AtomicU64,
    unwritten: AtomicU64,
}

impl Held {
    /// `(stored, unwritten)`.
    pub(super) fn bytes(&self) -> (u64, u64) {
        (
            self.stored.load(Ordering::SeqCst),
            self.unwritten.load(Ordering::SeqCst),
        )
    }
}

/// Bytes held back from the ceiling and the free-space floor until dropped.
#[derive(Debug)]
pub struct Reservation {
    pending: Option<(Arc<Held>, u64, u64)>,
}

impl Reservation {
    pub(super) fn new(held: Arc<Held>, stored: u64, unwritten: u64) -> Self {
        held.stored.fetch_add(stored, Ordering::SeqCst);
        held.unwritten.fetch_add(unwritten, Ordering::SeqCst);
        Self {
            pending: Some((held, stored, unwritten)),
        }
    }

    /// Holds nothing; for a deployment with no ceiling.
    pub fn none() -> Self {
        Self { pending: None }
    }
}

impl Drop for Reservation {
    fn drop(&mut self) {
        if let Some((held, stored, unwritten)) = self.pending.take() {
            held.stored.fetch_sub(stored, Ordering::SeqCst);
            held.unwritten.fetch_sub(unwritten, Ordering::SeqCst);
        }
    }
}
