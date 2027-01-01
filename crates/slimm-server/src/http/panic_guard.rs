// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A panic in a request handler answers that request with a 500 instead of
//! ending the process; a panic anywhere else still ends it.
//!
//! The release profile unwinds so a request panic can be caught at the router.
//! Background sweeps, socket tasks and anything spawned off a request have no
//! supervisor that would notice them dying, so for those [`install_hook`]
//! keeps the old abort-and-restart behavior. See decision 0059.

use axum::Router;
use std::any::Any;
use std::cell::Cell;
use std::panic::{AssertUnwindSafe, catch_unwind};

use axum::extract::Request;
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use tower_http::catch_panic::CatchPanicLayer;

use super::error::ApiError;

tokio::task_local! {
    static IN_REQUEST: ();
}

thread_local! {
    static CONTAINED: Cell<bool> = const { Cell::new(false) };
}

type PanicResponse = fn(Box<dyn Any + Send + 'static>) -> Response;

/// Marks the request's own task, so the panic hook can tell it apart.
pub(super) async fn mark_request(request: Request, next: Next) -> Response {
    IN_REQUEST.scope((), next.run(request)).await
}

/// Spawns part of a request onto its own task, still marked as a request, so
/// a panic in it reaches whoever awaits the handle instead of ending the process.
pub(crate) fn spawn_request<T, F>(work: F) -> tokio::task::JoinHandle<T>
where
    F: std::future::Future<Output = T> + Send + 'static,
    T: Send + 'static,
{
    let work = crate::sleep::visit::continued(work);
    crate::sleep::work::spawn("requests", as_request(work))
}

/// `work` marked as a request, for a task that somebody else spawns.
pub(super) fn as_request<F: std::future::Future>(
    work: F,
) -> impl std::future::Future<Output = F::Output> {
    IN_REQUEST.scope((), work)
}

/// Turns a caught request panic into the same 500 an [`ApiError::Internal`] sends.
pub(super) fn catch_layer() -> CatchPanicLayer<PanicResponse> {
    CatchPanicLayer::custom(internal_error as PanicResponse)
}

fn internal_error(_panic: Box<dyn Any + Send + 'static>) -> Response {
    tracing::error!("a request handler panicked; answered 500");
    ApiError::Internal.into_response()
}

/// A blocking job that panicked; the panic was caught and the process keeps running.
#[derive(Debug)]
pub struct Panicked;

/// Runs `work` on the blocking pool, catching a panic in it, which the process-ending hook
/// lets through. For jobs a handler awaits and can fall back from, such as image decoding.
pub async fn spawn_blocking_contained<T, F>(work: F) -> Result<T, Panicked>
where
    F: FnOnce() -> T + Send + 'static,
    T: Send + 'static,
{
    let joined = crate::blocking::blocking(move || {
        CONTAINED.set(true);
        let outcome = catch_unwind(AssertUnwindSafe(work));
        CONTAINED.set(false);
        outcome
    })
    .await;
    match joined {
        Ok(Ok(value)) => Ok(value),
        _ => {
            tracing::error!("a contained blocking job panicked");
            Err(Panicked)
        }
    }
}

const JPEG_WORKER_PREFIX: &str = "worker thread for component";

/// Whether a panic raised right now should end the process.
pub fn panic_ends_process() -> bool {
    !CONTAINED.get() && !is_jpeg_decoder_worker() && IN_REQUEST.try_with(|_| ()).is_err()
}

/// jpeg-decoder runs its own scoped worker threads; their death reaches the contained caller.
fn is_jpeg_decoder_worker() -> bool {
    std::thread::current()
        .name()
        .is_some_and(|name| name.starts_with(JPEG_WORKER_PREFIX))
}

/// Keeps the default report, then aborts unless the panic is on a request task.
pub fn install_hook() {
    let report = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        report(info);
        if panic_ends_process() {
            std::process::abort();
        }
    }));
}

/// Wraps `router` so a panicking handler answers 500 and the process keeps
/// serving; see [`catch_layer`]. Public so a test can wrap a route that panics.
pub fn guard_panics<S: Clone + Send + Sync + 'static>(router: Router<S>) -> Router<S> {
    router
        .layer(axum::middleware::from_fn(mark_request))
        .layer(catch_layer())
}
