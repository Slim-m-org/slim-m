// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message whose commit waits long for the second place is answered 503 before the request
//! timeout would answer 504, because an app sends a message again by itself only after the former.
//!
//! The send itself goes on in its own task (`finish_writes`), so it may still be stored after that
//! answer. The app sends it again under the same id, and then gets the stored message. That is why
//! this is for sends only: of anything without an id of the caller, a second try would make two.

use std::time::Duration;

use axum::extract::{MatchedPath, Request};
use axum::http::Method;
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use tokio::time::{MissedTickBehavior, interval};

use super::error::ApiError;
use crate::db::second_place;

/// Longer than the five seconds after which those that queue behind such a commit are answered, so
/// that a slow one that still succeeds says so, and less than any proxy or app waits.
const PATIENCE: Duration = Duration::from_secs(8);
const LOOK_EVERY: Duration = Duration::from_millis(250);

const SEND: &str = "/channels/{channel_id}/messages";

/// Belongs around `finish_writes`, or the send would be dropped with its answer.
pub(super) async fn answer_in_time(request: Request, next: Next) -> Response {
    let path = request.extensions().get::<MatchedPath>();
    let is_send = request.method() == Method::POST && path.is_some_and(|it| it.as_str() == SEND);
    if !is_send {
        return next.run(request).await;
    }
    if is_held_up() {
        return ApiError::cannot_save().into_response();
    }
    tokio::select! {
        biased;
        response = next.run(request) => response,
        () = held_up() => ApiError::cannot_save().into_response(),
    }
}

fn is_held_up() -> bool {
    second_place::held_up_since().is_some_and(|since| since.elapsed() >= PATIENCE)
}

async fn held_up() {
    let mut looks = interval(LOOK_EVERY);
    looks.set_missed_tick_behavior(MissedTickBehavior::Delay);
    while !is_held_up() {
        looks.tick().await;
    }
}
