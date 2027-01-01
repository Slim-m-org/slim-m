// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The ways to tokio's tasks and threads.
//!
//! Tokio compiles about 4 KB of its own for every type of future or closure it is handed.
//! Boxed here, that is compiled for each result and not for each of the server's many tasks.

use std::future::Future;
use std::pin::Pin;

use tokio::task::JoinHandle;

/// A future whose type tokio does not see, for a `JoinSet` or a tracker.
pub(crate) fn boxed<T>(
    work: impl Future<Output = T> + Send + 'static,
) -> Pin<Box<dyn Future<Output = T> + Send>> {
    Box::pin(work)
}

/// `tokio::spawn`, boxed. It does not keep the server awake: work that must is for `sleep::work::spawn`.
pub(crate) fn detached<T: Send + 'static>(
    work: impl Future<Output = T> + Send + 'static,
) -> JoinHandle<T> {
    tokio::spawn(boxed(work))
}

/// `tokio::task::spawn_blocking`, boxed.
pub(crate) fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> T + Send + 'static,
) -> JoinHandle<T> {
    let work: Box<dyn FnOnce() -> T + Send> = Box::new(work);
    tokio::task::spawn_blocking(work)
}
