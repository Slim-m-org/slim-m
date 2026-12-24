// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which requests the front door brings are of somebody this server knows. Only those begin the
//! quiet time anew.
//!
//! Known by the task and not by a handle: whoever checks a token is deep in the store.

use std::future::Future;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use axum::http::{HeaderName, HeaderValue, Request, Response};

use super::work::Link;

/// The front door sets it on what a device or a program does by itself.
const BACKGROUND: &str = "x-slimm-background";
/// For the front door on an answer: the asker has proven who they are.
const KNOWN: HeaderName = HeaderName::from_static("x-slimm-known");

tokio::task_local! {
    static VISIT: Arc<Visit>;
}

struct Visit {
    link: Link,
    is_background: bool,
    is_known: AtomicBool,
}

/// A token was right, or a session began just now.
pub(crate) fn known() {
    let _ = VISIT.try_with(|visit| {
        visit.is_known.store(true, Ordering::Release);
        if !visit.is_background {
            visit.link.used_by_somebody();
        }
    });
}

/// `work` for a task of its own that goes on with the request of this one.
pub(crate) fn continued<F: Future>(work: F) -> impl Future<Output = F::Output> {
    let visit = VISIT.try_with(Arc::clone).ok();
    async move {
        match visit {
            Some(visit) => VISIT.scope(visit, work).await,
            None => work.await,
        }
    }
}

/// Answers `request`, which came in where the front door is, and tells the door about the asker.
pub(crate) async fn answered<A, B, E, F>(
    link: Link,
    request: Request<A>,
    answer: impl FnOnce(Request<A>) -> F,
) -> Result<Response<B>, E>
where
    F: Future<Output = Result<Response<B>, E>>,
{
    let visit = Arc::new(Visit {
        link,
        is_background: request.headers().contains_key(BACKGROUND),
        is_known: AtomicBool::new(false),
    });
    let mut answer = VISIT.scope(visit.clone(), answer(request)).await?;
    if visit.is_known.load(Ordering::Acquire) {
        let yes = HeaderValue::from_static("1");
        answer.headers_mut().insert(KNOWN, yes);
    }
    Ok(answer)
}
