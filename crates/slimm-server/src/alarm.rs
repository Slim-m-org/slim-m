// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How whoever makes work tells the sweep that sleeps until there is some.

use std::sync::Arc;

use tokio::sync::Notify;

/// Rung after the work is stored, so that the sweep it wakes finds it. A ring nobody waits for yet
/// is kept for the next wait, and each `Alarm` has one waiter.
#[derive(Clone, Default)]
pub(crate) struct Alarm(Arc<Notify>);

impl Alarm {
    pub(crate) fn ring(&self) {
        self.0.notify_one();
    }

    pub(crate) async fn rung(&self) {
        self.0.notified().await;
    }
}

/// One per sweep that sleeps until a stored time is due.
#[derive(Clone, Default)]
pub(crate) struct Alarms {
    pub(crate) redraw: Alarm,
    pub(crate) module_timer: Alarm,
    pub(crate) poll_end: Alarm,
    pub(crate) join_notice: Alarm,
}
