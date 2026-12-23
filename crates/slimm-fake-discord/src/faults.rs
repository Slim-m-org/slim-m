// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What goes wrong on request.

use std::collections::HashSet;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};

use axum::body::Body;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use serde::Deserialize;

#[derive(Debug, Default, Clone, Deserialize)]
#[serde(default)]
pub struct Plan {
    /// Every nth request answers 500; 0 never.
    pub error_every: u64,
    /// Every nth answer stops halfway; 0 never.
    pub cut_every: u64,
    /// Added to every answer.
    pub latency_ms: u64,
    /// Channels the bot may see but not read.
    pub forbidden: HashSet<u64>,
    /// Files that are gone from the file store.
    pub gone_files: HashSet<u64>,
    /// The bot's token stopped working.
    pub token_revoked: bool,
    /// Searching answers "not indexed yet", as a new server does.
    pub no_search: bool,
    /// The Message Content Intent is off.
    pub no_content: bool,
    /// The bot may not ask who is in a thread.
    pub no_member_lists: bool,
}

#[derive(Default)]
pub struct Faults {
    plan: Mutex<Plan>,
    asked: AtomicU64,
}

impl Faults {
    pub fn set(&self, plan: Plan) {
        *self.plan.lock().expect("no panic holds this") = plan;
    }

    pub fn change(&self, edit: impl FnOnce(&mut Plan)) {
        edit(&mut self.plan.lock().expect("no panic holds this"));
    }

    pub fn read<T>(&self, look: impl FnOnce(&Plan) -> T) -> T {
        look(&self.plan.lock().expect("no panic holds this"))
    }

    pub fn file_is_gone(&self, id: u64) -> bool {
        self.read(|plan| plan.gone_files.contains(&id))
    }

    /// The failure this request gets instead of an answer, if it is its turn.
    pub fn next_failure(&self) -> Option<Response> {
        let (error, cut) = self.read(|plan| (plan.error_every, plan.cut_every));
        let turn = self.asked.fetch_add(1, Relaxed) + 1;
        if error > 0 && turn.is_multiple_of(error) {
            return Some(
                (
                    StatusCode::INTERNAL_SERVER_ERROR,
                    "500: Internal Server Error",
                )
                    .into_response(),
            );
        }
        (cut > 0 && turn.is_multiple_of(cut)).then(cut_short)
    }
}

/// Promises more than it sends, then drops the connection.
fn cut_short() -> Response {
    let parts = futures_util::stream::iter([
        Ok(axum::body::Bytes::from_static(b"[{\"id\": \"1")),
        Err(std::io::Error::other("cut")),
    ]);
    Response::new(Body::from_stream(parts))
}
