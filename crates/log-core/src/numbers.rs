// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a question is numbered with.

use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use crate::rules::{Rule, holds};

/// The one counter of a process. Every [`crate::Home`], [`crate::Copy`] and [`crate::TakeOver`] in it
/// gets a clone, so no number is ever given out twice there, and a late answer to a machine that is
/// gone fits nothing that a later one asked.
#[derive(Debug, Clone, Default)]
pub struct Numbers(Arc<AtomicU64>);

impl Numbers {
    pub(crate) fn of_process(&self) -> Self {
        if holds(Rule::OwnAnswers, true) {
            self.clone()
        } else {
            Self::default()
        }
    }

    pub(crate) fn take(&self) -> u64 {
        self.0.fetch_add(1, Ordering::Relaxed) + 1
    }
}
