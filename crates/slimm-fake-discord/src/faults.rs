// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What goes wrong on request.

use std::collections::HashSet;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering::Relaxed};
use std::time::{Duration, Instant};

use axum::body::Body;
use axum::http::{StatusCode, header};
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
    /// The file store refuses with 429 when more than this many are fetched at once; 0 never.
    pub files_at_once: u64,
    /// The file store refuses everything.
    pub no_files: bool,
    /// For how many seconds it says so.
    pub no_files_for: u64,
    /// Emoji and profile pictures are refused for so many seconds; 0 never.
    pub no_pictures_for: u64,
    /// The bot's token stopped working.
    pub token_revoked: bool,
    /// Somebody made a new token, and the old one stopped working.
    pub new_token: Option<String>,
    /// That token belongs to another bot.
    pub is_other_bot: bool,
    /// Searching answers "not indexed yet", as a new server does.
    pub no_search: bool,
    /// Added to every count, as an index does that is behind.
    pub miscounts_by: i64,
    /// Channels whose count does not come before they are taken out of here.
    pub held_counts: HashSet<u64>,
    /// The Message Content Intent is off.
    pub no_content: bool,
    /// The bot may not ask who is in a thread.
    pub no_member_lists: bool,
}

#[derive(Default)]
pub struct Faults {
    plan: Mutex<Plan>,
    asked: AtomicU64,
    files: Mutex<FileStore>,
}

/// What the file store saw while it had a limit.
#[derive(Debug, Default, Clone, Copy)]
pub struct FileStore {
    open: u64,
    pub most_at_once: u64,
    pub refused: u64,
    /// Asked for long after a refusal, but before the time it named was over.
    pub too_early: u64,
    refused_at: Option<Instant>,
}

/// What a refusal of the file store asks to wait.
const FILE_WAIT: Duration = Duration::from_secs(1);
/// How long a fetch takes while the store has a limit, so that some overlap.
const FILE_TAKES: Duration = Duration::from_millis(20);
/// Requests that were on their way when one was refused arrive within this.
const ON_ITS_WAY: Duration = Duration::from_millis(500);

/// One fetch that goes on.
pub struct FileTurn<'a>(&'a Faults);

impl Drop for FileTurn<'_> {
    fn drop(&mut self) {
        self.0.files.lock().expect("no panic holds this").open -= 1;
    }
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

    pub fn file_store(&self) -> FileStore {
        *self.files.lock().expect("no panic holds this")
    }

    /// Lets a file be fetched, or refuses because too many are.
    pub async fn file_turn(&self) -> Result<FileTurn<'_>, Box<Response>> {
        let (limit, is_shut) = self.read(|plan| (plan.files_at_once, plan.no_files));
        if is_shut {
            let seconds = self.read(|plan| plan.no_files_for);
            let wait = [(header::RETRY_AFTER, seconds.to_string())];
            return Err(Box::new(
                (StatusCode::TOO_MANY_REQUESTS, wait).into_response(),
            ));
        }
        {
            let mut store = self.files.lock().expect("no panic holds this");
            let since = store.refused_at.map(|at| at.elapsed());
            let is_early = since.is_some_and(|since| (ON_ITS_WAY..FILE_WAIT).contains(&since));
            store.too_early += u64::from(is_early);
            if limit > 0 && store.open >= limit {
                store.refused += 1;
                store.refused_at = Some(Instant::now());
                let wait = [(header::RETRY_AFTER, FILE_WAIT.as_secs().to_string())];
                return Err(Box::new(
                    (StatusCode::TOO_MANY_REQUESTS, wait).into_response(),
                ));
            }
            store.open += 1;
            store.most_at_once = store.most_at_once.max(store.open);
        }
        let turn = FileTurn(self);
        if limit > 0 {
            tokio::time::sleep(FILE_TAKES).await;
        }
        Ok(turn)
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
