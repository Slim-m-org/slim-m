// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How a background sweep is started and kept ticking.

use crate::sleep::work;
use crate::store;

/// Spawns one background sweep on the model every sweep follows.
///
/// Detached and best-effort: a failed pass is logged where it failed and
/// retried on the next tick, never propagated, because nothing a request does
/// depends on it.
///
/// Wait-first: the leading `tick` waits out the interval rather than firing at
/// startup, so a container that crash-loops does not hammer the same delete on
/// every boot.
///
/// A combinator rather than six copies of the same five lines, because the
/// part worth not getting wrong is the shape and not the bodies. A sweep that
/// forgot the leading `tick` would run on every boot and nothing would say so;
/// written this way it cannot be forgotten. Each caller hands over a closure
/// rather than a future, since the pass runs again on every tick - the handles
/// these capture (`Store`, `Hub`, `VoiceService`, `Media`, `PushSender`) are
/// `Arc` clones, bar `Media`'s two owned `PathBuf`s - and that one is captured
/// only by the hourly and six-hourly sweeps, never the two-second ring.
pub(crate) fn spawn_sweep<F, Fut>(interval: std::time::Duration, pass: F)
where
    F: Fn() -> Fut + Send + 'static,
    Fut: std::future::Future<Output = ()> + Send + 'static,
{
    spawn_sweep_after(std::future::ready(interval), interval, pass);
}

/// How long a sweep that is already overdue at boot waits before its first pass.
///
/// Short rather than zero so a crash loop still gets its work done between crashes without
/// every boot starting a delete at once.
pub(super) const OVERDUE_START_DELAY: std::time::Duration = std::time::Duration::from_secs(30);

/// [`spawn_sweep`] for a sweep that records its runs under `name`: the first pass is timed from
/// the recorded `last_run_at`, so a server that restarts more often than `interval` still
/// sweeps. A recent run or started pass keeps the crash-loop protection, so a pass that crashes
/// the process still waits its interval; an overdue or unrecorded one runs after [`OVERDUE_START_DELAY`].
pub(crate) fn spawn_recorded_sweep<F, Fut>(
    store: store::Store,
    name: &'static str,
    interval: std::time::Duration,
    pass: F,
) where
    F: Fn() -> Fut + Send + 'static,
    Fut: std::future::Future<Output = ()> + Send + 'static,
{
    let attempts = store.clone();
    let first = async move {
        let last_run_at = match store.last_sweep_activity(name).await {
            Ok(last) => last,
            Err(err) => {
                tracing::warn!(error = %err, sweep = name, "could not read the last sweep run");
                return interval;
            }
        };
        first_delay(last_run_at, store::now_ms(), interval)
    };
    spawn_sweep_after(first, interval, move || {
        let stamped = stamp_attempt(attempts.clone(), name);
        let running = pass();
        async move {
            stamped.await;
            running.await;
        }
    });
}

/// Stamps a pass as started, so a pass that crashes the process still waits its interval after the next boot.
async fn stamp_attempt(store: store::Store, name: &'static str) {
    if let Err(err) = store.record_sweep_attempt(name).await {
        tracing::warn!(error = %err, sweep = name, "could not stamp a sweep attempt");
    }
}

/// When the first pass is due given the last recorded run, if any.
pub(super) fn first_delay(
    last_run_at: Option<i64>,
    now_ms: i64,
    interval: std::time::Duration,
) -> std::time::Duration {
    let at_least = crate::sleep::unless_woken(OVERDUE_START_DELAY);
    let Some(last) = last_run_at else {
        return at_least;
    };
    let elapsed = std::time::Duration::from_millis(now_ms.saturating_sub(last).max(0) as u64);
    interval.saturating_sub(elapsed).max(at_least).min(interval)
}

pub(crate) fn spawn_sweep_after<F, Fut>(
    first_delay: impl std::future::Future<Output = std::time::Duration> + Send + 'static,
    interval: std::time::Duration,
    pass: F,
) where
    F: Fn() -> Fut + Send + 'static,
    Fut: std::future::Future<Output = ()> + Send + 'static,
{
    let pass = move || -> Boxed<()> { Box::pin(pass()) };
    crate::blocking::detached(sweep_forever(
        Box::pin(first_delay),
        interval,
        Box::new(pass),
    ));
}

type Boxed<T> = std::pin::Pin<Box<dyn std::future::Future<Output = T> + Send>>;

/// Boxed, so that the binary holds this loop once and not once for every sweep.
async fn sweep_forever(
    first_delay: Boxed<std::time::Duration>,
    interval: std::time::Duration,
    pass: Box<dyn Fn() -> Boxed<()> + Send>,
) {
    let start = tokio::time::Instant::now() + first_delay.await;
    let mut ticker = tokio::time::interval_at(start, interval);
    loop {
        ticker.tick().await;
        let _pass = work::pass().await;
        let running = pass();
        running.await;
    }
}
