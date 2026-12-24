// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A request that writes runs to its end even when nobody waits for its answer any more.
//!
//! A connection that closes and the request timeout both drop a handler wherever it is waiting,
//! which can be between its commit and the live event. The write is then stored and nobody is
//! told, and a retry finds nothing left to do. So the handler gets a task of its own.
//!
//! That takes the timeout off the work, hence three rules: it has a limit of its own; a body that
//! was not read in full by the time the request is gone fails, so nothing waits for the rest and
//! no half of it is taken for the whole; and the in-flight cap belongs inside this layer, so the
//! place is held for as long as the work runs. Uploads stay outside: they can be resumed, and
//! what they leave behind is swept.

use std::future::Future;
use std::pin::Pin;
use std::sync::LazyLock;
use std::task::{Context, Poll};
use std::time::Duration;

use axum::Router;
use axum::body::{Body, Bytes, HttpBody};
use axum::extract::{MatchedPath, Request};
use axum::http::StatusCode;
use axum::middleware::{Next, from_fn};
use axum::response::IntoResponse;
use hyper::body::{Frame, SizeHint};
use tokio_util::sync::{CancellationToken, WaitForCancellationFutureOwned};
use tokio_util::task::TaskTracker;
use tracing::Instrument;

/// How much longer than its answer may take a write may go on.
const LONGER_THAN_THE_ANSWER: Duration = Duration::from_secs(90);

/// Installing or enabling a module can wait for its connector's image, which the connector's own
/// client gives up on after eleven minutes.
const MODULE_LIMIT: Duration = Duration::from_secs(15 * 60);
const MODULE_ROUTES: &str = "/space/dock/";

/// Every write under way, whether or not somebody waits for it.
static RUNNING: LazyLock<TaskTracker> = LazyLock::new(TaskTracker::new);

/// Resolves once no write is under way. For the shutdown, when no new ones come.
pub(crate) async fn all_finished() {
    RUNNING.close();
    RUNNING.wait().await;
}

/// Lets every write of `router` run on for a while after its answer, due within `answered`, is
/// given up. Public so a test can wrap routes of its own.
pub fn finish_writes<S>(router: Router<S>, answered: Duration) -> Router<S>
where
    S: Clone + Send + Sync + 'static,
{
    let limit = answered + LONGER_THAN_THE_ANSWER;
    router.layer(from_fn(move |request: Request, next: Next| async move {
        if request.method().is_safe() {
            return next.run(request).await;
        }
        let path = request.extensions().get::<MatchedPath>().cloned();
        let is_module = path
            .as_ref()
            .is_some_and(|path| path.as_str().starts_with(MODULE_ROUTES));
        let limit = if is_module { MODULE_LIMIT } else { limit };
        let caller = CancellationToken::new();
        let gone = Box::pin(caller.clone().cancelled_owned());
        let work = next.run(request.map(|body| Body::new(Watched { body, gone })));
        let _until_answered = caller.drop_guard();
        let work = async move {
            match tokio::time::timeout(limit, work).await {
                Ok(response) => response,
                Err(_) => {
                    let path = path.as_ref().map_or("", MatchedPath::as_str);
                    tracing::error!(path, ?limit, "a write took too long and was cut off");
                    StatusCode::GATEWAY_TIMEOUT.into_response()
                }
            }
        };
        finished(work).await
    }))
}

async fn finished<F>(work: F) -> F::Output
where
    F: Future + Send + 'static,
    F::Output: Send + 'static,
{
    let work = super::panic_guard::as_request(work).in_current_span();
    match RUNNING.spawn(work).await {
        Ok(done) => done,
        Err(failed) => match failed.try_into_panic() {
            // Raised again here, so the router's catch still answers it with a 500.
            Ok(panic) => std::panic::resume_unwind(panic),
            // Only a runtime that is shutting down cancels the task, and it drops this too.
            Err(_) => std::future::pending().await,
        },
    }
}

/// A request body that fails as soon as nobody waits for the answer, unless it was read in full.
/// The connection only stops sending then, which would look like the end of the body, and what a
/// drain takes away from it (see `upload_drain`) would never come.
struct Watched {
    body: Body,
    gone: Pin<Box<WaitForCancellationFutureOwned>>,
}

impl HttpBody for Watched {
    type Data = Bytes;
    type Error = axum::Error;

    fn poll_frame(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
    ) -> Poll<Option<Result<Frame<Bytes>, axum::Error>>> {
        if !self.body.is_end_stream() && self.gone.as_mut().poll(cx).is_ready() {
            let gone = std::io::Error::from(std::io::ErrorKind::ConnectionAborted);
            return Poll::Ready(Some(Err(axum::Error::new(gone))));
        }
        Pin::new(&mut self.body).poll_frame(cx)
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
