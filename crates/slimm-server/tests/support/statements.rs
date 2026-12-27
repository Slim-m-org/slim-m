// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How many statements the server ran, from sqlx's own events, which come from each connection's
//! thread: so the counter is global, and a test that uses it is the only one of its process.

use std::fmt::Debug;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use tracing::Subscriber;
use tracing::field::{Field, Visit};
use tracing_subscriber::layer::{Context, Layer};

/// Leaves out the settings of a new connection. The pool opens one whenever the last has not come
/// back yet, so those tell of the moment and not of the work.
pub struct CountQueries(pub Arc<AtomicUsize>);

#[derive(Default)]
struct Summary(String);

impl Visit for Summary {
    fn record_debug(&mut self, field: &Field, value: &dyn Debug) {
        if field.name() == "summary" {
            self.0 = format!("{value:?}");
        }
    }
}

impl<S: Subscriber> Layer<S> for CountQueries {
    fn on_event(&self, event: &tracing::Event<'_>, _ctx: Context<'_, S>) {
        if event.metadata().target() != "sqlx::query" {
            return;
        }
        let mut summary = Summary::default();
        event.record(&mut summary);
        if !summary.0.trim_start_matches('"').starts_with("PRAGMA ") {
            self.0.fetch_add(1, Ordering::Relaxed);
        }
    }
}
