// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Dropping a request after its write committed, and counting what the hub announced.

use std::future::Future;
use std::task::Poll;
use std::time::Duration;

use slimm_server::hub::Event;
use tokio::sync::broadcast::Receiver;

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

/// How many events `matches` accepts before the hub goes quiet, looking inside the sequence stamp.
pub async fn count_events(events: &mut Receiver<Event>, matches: impl Fn(&Event) -> bool) -> usize {
    let mut seen = 0;
    while let Ok(Ok(event)) = tokio::time::timeout(Duration::from_millis(500), events.recv()).await
    {
        let inner = match &event {
            Event::Stamped { event, .. } => event,
            other => other,
        };
        if matches(inner) {
            seen += 1;
        }
    }
    seen
}
