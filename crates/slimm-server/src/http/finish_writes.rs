// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A request that writes runs to its end even when nobody waits for its answer any more.
//!
//! A connection that closes and the request timeout both drop a handler wherever it is waiting,
//! which can be between its commit and the live event. The write is then stored and nobody is
//! told, and a retry finds nothing left to do. So the handler gets a task of its own.
//!
//! That takes the timeout off the work, hence these rules: it has a limit of its own; it keeps
//! its place under the in-flight cap; an account with a few going on alone begins no more; and a
//! body that was not read in full by the time the caller is gone fails, so nothing waits for the
//! rest and no half of it is taken for the whole. Uploads stay outside: they can be resumed, and
//! what they leave behind is swept.

use std::collections::HashMap;
use std::future::Future;
use std::pin::Pin;
use std::sync::{Arc, LazyLock, Mutex, MutexGuard, PoisonError};
use std::task::{Context, Poll};
use std::time::Duration;

use axum::Router;
use axum::body::{Body, Bytes, HttpBody};
use axum::extract::{MatchedPath, Request};
use axum::http::{HeaderMap, StatusCode, header};
use axum::middleware::{Next, from_fn};
use axum::response::{IntoResponse, Response};
use hyper::body::{Frame, SizeHint};
use tokio::time::Instant;
use tokio_util::sync::{CancellationToken, WaitForCancellationFutureOwned};
use tokio_util::task::TaskTracker;
use tracing::Instrument;

use super::error::ApiError;
use super::load_limits::InflightSlot;

/// How much longer than its answer may take a write may go on.
const LONGER_THAN_THE_ANSWER: Duration = Duration::from_secs(90);

/// Installing or enabling a module can wait for its connector's image, which the connector's own
/// client gives up on after up to eighteen minutes.
const MODULE_LIMIT: Duration = Duration::from_secs(20 * 60);
const MODULE_ROUTES: &str = "/space/dock/";

/// The time after a cut for the row in the admin log: three tries, each of which may wait ten
/// seconds for a connection, and some to spare.
const TIME_FOR_THE_ROW: Duration = Duration::from_secs(60);

/// An account with this many writes going on without their caller begins no more until one ends.
/// Changes in the admin log do not count, since one of those must never be refused for others.
const ALONE_PER_ACCOUNT: usize = 8;

/// Every write under way, whether or not somebody waits for it.
static RUNNING: LazyLock<TaskTracker> = LazyLock::new(TaskTracker::new);

/// The writes going on alone, by the rate limiter's key of whoever sent them.
static ALONE: LazyLock<Mutex<HashMap<String, usize>>> = LazyLock::new(Mutex::default);

tokio::task_local! {
    static CALLER: Caller;
}

/// Whoever waits for the write that the current task carries out.
#[derive(Clone)]
struct Caller {
    has_left: CancellationToken,
    is_logged: bool,
    whose: Arc<Mutex<Whose>>,
}

#[derive(Default)]
struct Whose {
    key: Option<String>,
    alone: Option<Alone>,
}

impl Caller {
    fn new(is_logged: bool) -> Self {
        Self {
            has_left: CancellationToken::new(),
            is_logged,
            whose: Arc::default(),
        }
    }

    fn is(&self, key: &str) -> Result<(), ApiError> {
        let mut whose = self.whose();
        let is_news = match &whose.key {
            None => true,
            // An account says more than an address, and the other way round nothing new.
            Some(known) => known != key && key.starts_with("u:"),
        };
        if self.is_logged || !is_news {
            return Ok(());
        }
        if alone()
            .get(key)
            .is_some_and(|count| *count >= ALONE_PER_ACCOUNT)
        {
            return Err(ApiError::RateLimited {
                retry_after_seconds: 5,
            });
        }
        whose.key = Some(key.to_owned());
        if self.has_left.is_cancelled() {
            whose.alone = Some(Alone::start(key));
        }
        Ok(())
    }

    /// Counts the write from the moment nobody waits for it.
    async fn count_once_left(&self) {
        self.has_left.cancelled().await;
        let mut whose = self.whose();
        if !self.is_logged && whose.alone.is_none() {
            whose.alone = whose.key.as_deref().map(Alone::start);
        }
    }

    fn whose(&self) -> MutexGuard<'_, Whose> {
        self.whose.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// Says whose write this is, by their key at the rate limiter, once that is known and before
/// anything is written. Refused when too many of theirs go on without a caller already.
pub(super) fn belongs_to(key: &str) -> Result<(), ApiError> {
    let known = CALLER.try_with(|caller| caller.is(key));
    known.unwrap_or(Ok(()))
}

/// Resolves when nobody waits for the answer any more; for a handler that has written nothing yet.
pub(super) async fn caller_left() {
    match CALLER.try_with(|caller| caller.has_left.clone()) {
        Ok(has_left) => has_left.cancelled().await,
        Err(_) => std::future::pending().await,
    }
}

/// When the handler of a change in the admin log is cut off; its row is written after that.
#[derive(Clone, Copy)]
pub(super) struct HandlerEnds(pub(super) Instant);

/// Resolves once no write is under way. For the shutdown, when no new ones come.
pub(crate) async fn all_finished() {
    RUNNING.close();
    RUNNING.wait().await;
}

/// Lets every write of `router` run on for a while after its answer, due within `answered`, is
/// given up. Belongs inside the in-flight cap, whose place it takes over.
pub(crate) fn finish_writes<S>(router: Router<S>, answered: Duration) -> Router<S>
where
    S: Clone + Send + Sync + 'static,
{
    finish_writes_within(router, answered + LONGER_THAN_THE_ANSWER)
}

/// [`finish_writes`] with the limit spelled out, for a test with routes of its own.
pub fn finish_writes_within<S>(router: Router<S>, limit: Duration) -> Router<S>
where
    S: Clone + Send + Sync + 'static,
{
    router.layer(from_fn(move |request, next| finish(request, next, limit)))
}

async fn finish(mut request: Request, next: Next, limit: Duration) -> Response {
    if request.method().is_safe() {
        return next.run(request).await;
    }
    let path = request.extensions().get::<MatchedPath>().cloned();
    let path_text = path.as_ref().map_or("", MatchedPath::as_str);
    let limit = match path_text.starts_with(MODULE_ROUTES) {
        true => MODULE_LIMIT,
        false => limit,
    };
    let is_logged = super::admin_audit::is_audited(request.method(), path_text);
    request
        .extensions_mut()
        .insert(HandlerEnds(Instant::now() + limit));
    let limit = match is_logged {
        true => limit + TIME_FOR_THE_ROW,
        false => limit,
    };
    let slot = request.extensions_mut().remove::<InflightSlot>();

    let caller = Caller::new(is_logged);
    let _until_answered = caller.has_left.clone().drop_guard();
    let request = watched(request, caller.has_left.clone());
    let work = CALLER.scope(caller.clone(), next.run(request));
    let on_its_own = async move {
        let _slot = slot;
        let work = async {
            tokio::pin!(work);
            tokio::select! {
                biased;
                response = &mut work => return response,
                () = caller.count_once_left() => {}
            }
            work.await
        };
        tokio::time::timeout(limit, work).await.unwrap_or_else(|_| {
            let path = path.as_ref().map_or("", MatchedPath::as_str);
            tracing::error!(path, ?limit, "a write took too long and was cut off");
            StatusCode::GATEWAY_TIMEOUT.into_response()
        })
    };
    finished(on_its_own).await
}

/// One write going on without its caller, counted until dropped.
struct Alone(String);

impl Alone {
    fn start(key: &str) -> Self {
        *alone().entry(key.to_owned()).or_default() += 1;
        Self(key.to_owned())
    }
}

impl Drop for Alone {
    fn drop(&mut self) {
        let mut counts = alone();
        if let Some(count) = counts.get_mut(&self.0) {
            *count -= 1;
            if *count == 0 {
                counts.remove(&self.0);
            }
        }
    }
}

fn alone() -> MutexGuard<'static, HashMap<String, usize>> {
    ALONE.lock().unwrap_or_else(PoisonError::into_inner)
}

/// Runs `work` in a task of its own, which goes on when this is dropped and which a stop of the
/// server waits for.
pub(super) async fn finished<F>(work: F) -> F::Output
where
    F: Future + Send + 'static,
    F::Output: Send + 'static,
{
    // Whoever writes counts as somebody who uses the server, like whoever reads.
    let work =
        crate::sleep::visit::continued(super::panic_guard::as_request(work)).in_current_span();
    match RUNNING.spawn(crate::blocking::boxed(work)).await {
        Ok(done) => done,
        Err(failed) => match failed.try_into_panic() {
            // Raised again here, so the router's catch still answers it with a 500.
            Ok(panic) => std::panic::resume_unwind(panic),
            // Only a runtime that is shutting down cancels the task, and it drops this too.
            Err(_) => std::future::pending().await,
        },
    }
}

/// A request body that fails once nobody waits for the answer, unless all of it had arrived.
/// The connection only stops sending then, which would look like the end of the body.
struct Watched {
    body: Body,
    gone: Pin<Box<WaitForCancellationFutureOwned>>,
    has_left: CancellationToken,
    /// What is still to come, or `None` when the caller did not say how long the body is.
    missing: Option<u64>,
}

fn watched(request: Request, has_left: CancellationToken) -> Request {
    let missing = declared_length(request.headers());
    request.map(|body| {
        Body::new(Watched {
            body,
            gone: Box::pin(has_left.clone().cancelled_owned()),
            has_left,
            missing,
        })
    })
}

/// HTTP/1 has no body when neither header is there.
fn declared_length(headers: &HeaderMap) -> Option<u64> {
    if headers.contains_key(header::TRANSFER_ENCODING) {
        return None;
    }
    match headers.get(header::CONTENT_LENGTH) {
        Some(length) => length.to_str().ok()?.parse().ok(),
        None => Some(0),
    }
}

fn aborted() -> Poll<Option<Result<Frame<Bytes>, axum::Error>>> {
    let gone = std::io::Error::from(std::io::ErrorKind::ConnectionAborted);
    Poll::Ready(Some(Err(axum::Error::new(gone))))
}

impl HttpBody for Watched {
    type Data = Bytes;
    type Error = axum::Error;

    fn poll_frame(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
    ) -> Poll<Option<Result<Frame<Bytes>, axum::Error>>> {
        // First what has arrived: a caller may send everything and leave at once.
        match Pin::new(&mut self.body).poll_frame(cx) {
            Poll::Ready(Some(Ok(frame))) => {
                let length = frame.data_ref().map_or(0, |data| data.len() as u64);
                self.missing = self.missing.map(|missing| missing.saturating_sub(length));
                Poll::Ready(Some(Ok(frame)))
            }
            Poll::Ready(None) if self.missing != Some(0) && self.has_left.is_cancelled() => {
                aborted()
            }
            Poll::Pending if self.gone.as_mut().poll(cx).is_ready() => aborted(),
            other => other,
        }
    }

    fn is_end_stream(&self) -> bool {
        self.body.is_end_stream()
    }

    fn size_hint(&self) -> SizeHint {
        self.body.size_hint()
    }
}

#[cfg(test)]
mod tests;
