// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Dropping a request after its write committed, and counting what the hub announced.

use std::future::Future;
use std::task::Poll;
use std::time::Duration;

use slimm_server::hub::Event;
use tokio::sync::broadcast::Receiver;
use tokio::time::Instant;

/// Polls `request` one step at a time and drops it at its first wait once `committed` holds.
///
/// The work may finish on a task of its own while `committed` is read; that only fails if nothing was stored.
pub async fn drop_after_commit<R, C>(request: R, mut committed: impl FnMut() -> C)
where
    R: Future,
    C: Future<Output = bool>,
{
    let mut request = Box::pin(request);
    loop {
        let finished =
            std::future::poll_fn(|cx| Poll::Ready(request.as_mut().poll(cx).is_ready())).await;
        if committed().await {
            break;
        }
        assert!(!finished, "the request finished without committing");
    }
}

/// How long an announcement may take; only a missing one costs it.
const TOLD_WITHIN: Duration = Duration::from_secs(30);

/// How many events `matches` accepts, looking inside the sequence stamp.
///
/// The work may still be finishing on a task of its own, so this waits for the `expected` ones and
/// only then takes a quiet hub as the end.
pub async fn count_events(
    events: &mut Receiver<Event>,
    expected: usize,
    matches: impl Fn(&Event) -> bool,
) -> usize {
    let mut seen = 0;
    let told_by = Instant::now() + TOLD_WITHIN;
    loop {
        let until = match seen < expected {
            true => told_by,
            false => Instant::now() + Duration::from_millis(500),
        };
        let Ok(Ok(event)) = tokio::time::timeout_at(until, events.recv()).await else {
            return seen;
        };
        let inner = match &event {
            Event::Stamped { event, .. } => event,
            other => other,
        };
        if matches(inner) {
            seen += 1;
        }
    }
}
