// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What goes wrong on request.

use std::collections::{HashMap, HashSet};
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
    /// How long an answer is on its way after it was made.
    pub answer_ms: u64,
    /// Every nth change is done and answered with an error all the same; 0 never.
    pub lose_every: u64,
    /// The bot may not make webhooks.
    pub no_webhooks: bool,
    /// Webhooks whose address Discord refuses with a 401.
    pub refused_hooks: HashSet<u64>,
    /// Webhook messages with this in their words are refused; empty refuses none.
    pub refused_words: String,
    /// The bot may not read who is banned.
    pub no_bans: bool,
    /// Channels the bot may see but not read.
    pub forbidden: HashSet<u64>,
    /// Files that are gone from the file store, and people whose usual picture is.
    pub gone_files: HashSet<u64>,
    /// The file store refuses with 429 when more than this many are fetched at once; 0 never.
    pub files_at_once: u64,
    /// Emoji and profile pictures are refused with 403, as an address that ran out is.
    pub no_pictures: bool,
    /// The file store refuses everything.
    pub no_files: bool,
    /// For how many seconds it says so.
    pub no_files_for: u64,
    /// Emoji and profile pictures are refused for so many seconds; 0 never.
    pub no_pictures_for: u64,
    /// Every picture that was sent is one of so many noisy photos; 0 is a small one of its own.
    pub photos: u64,
    /// Nobody gets a new address for one that ran out, as at a gate that only lets reads through.
    pub no_fresh_addresses: bool,
    /// Files whose address makes Discord refuse a whole list of them.
    pub odd_addresses: HashSet<u64>,
    /// With what status that question fails every time; 0 never.
    pub fresh_addresses_fail: u16,
    /// How many bytes some files and gifs have, which nobody says before they are fetched.
    pub sizes: HashMap<u64, usize>,
    /// How often the gif of a number still answers 500 before it comes.
    pub gifs_down_for: HashMap<u64, u32>,
    /// Gifs whose service answers 429, and for how many seconds it says so.
    pub gifs_refused_for: HashMap<u64, u64>,
    /// How much later a gif comes that was asked for before.
    pub gifs_slow_again_ms: u64,
    /// Every nth of them is refused for a second; 0 never.
    pub picture_rests_every: usize,
    /// They answer 500.
    pub error_pictures: bool,
    /// They are not answered while this is set.
    pub holds_pictures: bool,
    /// Emoji and stickers that are gone from the file store.
    pub gone_pictures: HashSet<u64>,
    /// Emoji that do not move, and are refused as a kind that does.
    pub still_pictures: HashSet<u64>,
    /// Emoji that move and are refused as a gif, because they were uploaded as something newer.
    pub no_gif: HashSet<u64>,
    /// Emoji that answer 500 as WebP.
    pub broken_webp: HashSet<u64>,
    /// Pictures of more than a megabyte, unless a size is asked for.
    pub big_pictures: HashSet<u64>,
    /// Pictures and sounds that answer 500 so many times before they come.
    pub fails_first: HashMap<u64, u64>,
    /// What is sent for some of them in place of a picture of theirs.
    pub odd_pictures: HashMap<u64, Vec<u8>>,
    /// The hash of the server's banner; none unless set.
    pub banner: Option<String>,
    /// The banner's address answers with something that is no picture.
    pub broken_banner: bool,
    /// The banner is asked for and never comes.
    pub hang_banner: bool,
    /// It comes only once this is over.
    pub hold_banner: bool,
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
    written: AtomicU64,
    banners: AtomicU64,
    files: Mutex<FileStore>,
    gifs: Mutex<HashMap<u64, u64>>,
    pictures: Mutex<Vec<String>>,
}

/// What the file store saw while it had a limit.
#[derive(Debug, Default, Clone, Copy)]
pub struct FileStore {
    open: u64,
    pub most_at_once: u64,
    pub refused: u64,
    /// Asked for long after a refusal, but before the time it named was over.
    pub too_early: u64,
    pub pictures_refused: u64,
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

    pub fn count_banner(&self) {
        self.banners.fetch_add(1, Relaxed);
    }

    pub fn banners_asked(&self) -> u64 {
        self.banners.load(Relaxed)
    }

    /// The bytes of a file or gif in the size it was given here.
    pub fn sized(&self, id: u64, mut bytes: Vec<u8>) -> Vec<u8> {
        if let Some(size) = self.read(|plan| plan.sizes.get(&id).copied()) {
            bytes.resize(size, 0);
        }
        bytes
    }

    pub fn file_is_gone(&self, id: u64) -> bool {
        self.read(|plan| plan.gone_files.contains(&id))
    }

    pub fn loses_answer(&self) -> bool {
        let every = self.read(|plan| plan.lose_every);
        let turn = self.written.fetch_add(1, Relaxed) + 1;
        every > 0 && turn.is_multiple_of(every)
    }

    pub(crate) fn saw_picture(&self, path: String) {
        let mut pictures = self.pictures.lock().expect("no panic holds this");
        pictures.push(path);
    }

    /// For how many seconds the picture asked for last is refused, if it is.
    pub(crate) fn picture_rest(&self) -> Option<u64> {
        let (always, every) = self.read(|plan| (plan.no_pictures_for, plan.picture_rests_every));
        let asked = self.pictures.lock().expect("no panic holds this").len();
        let is_turn = every > 0 && asked.is_multiple_of(every);
        Some(always)
            .filter(|seconds| *seconds > 0)
            .or(is_turn.then_some(1))
    }

    /// Returns once pictures are answered.
    pub(crate) async fn picture_turn(&self) {
        while self.read(|plan| plan.holds_pictures) {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
    }

    /// Whether `id` still has to fail; each time counts.
    pub(crate) fn fails_now(&self, id: u64) -> bool {
        let mut plan = self.plan.lock().expect("no panic holds this");
        let left = plan.fails_first.get_mut(&id).filter(|left| **left > 0);
        left.map(|left| *left -= 1).is_some()
    }

    /// The paths of all emoji, stickers and profile pictures asked for, in order.
    pub fn pictures_asked(&self) -> Vec<String> {
        self.pictures.lock().expect("no panic holds this").clone()
    }

    pub fn file_store(&self) -> FileStore {
        *self.files.lock().expect("no panic holds this")
    }

    /// What a request for a picture gets while none are handed out.
    pub fn picture_refusal(&self) -> Option<Response> {
        let (wait, is_shut) = self.read(|plan| (plan.no_pictures_for, plan.no_pictures));
        if wait == 0 && !is_shut {
            return None;
        }
        self.files
            .lock()
            .expect("no panic holds this")
            .pictures_refused += 1;
        if is_shut {
            return Some(StatusCode::FORBIDDEN.into_response());
        }
        let wait = [(header::RETRY_AFTER, wait.to_string())];
        Some((StatusCode::TOO_MANY_REQUESTS, wait).into_response())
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

    /// How often each gif was asked for.
    pub fn gifs_asked(&self) -> HashMap<u64, u64> {
        self.gifs.lock().expect("no panic holds this").clone()
    }

    /// What the gif `id` gets this time instead of its bytes, if anything.
    pub async fn gif_failure(&self, id: u64) -> Option<Response> {
        let asked = {
            let mut gifs = self.gifs.lock().expect("no panic holds this");
            let asked = gifs.entry(id).or_default();
            *asked += 1;
            *asked
        };
        let slow = self.read(|plan| plan.gifs_slow_again_ms);
        if asked > 1 && slow > 0 {
            tokio::time::sleep(Duration::from_millis(slow)).await;
        }
        if let Some(seconds) = self.read(|plan| plan.gifs_refused_for.get(&id).copied()) {
            let wait = [(header::RETRY_AFTER, seconds.to_string())];
            return Some((StatusCode::TOO_MANY_REQUESTS, wait).into_response());
        }
        let mut plan = self.plan.lock().expect("no panic holds this");
        let left = plan.gifs_down_for.get_mut(&id).filter(|left| **left > 0)?;
        *left -= 1;
        Some(StatusCode::INTERNAL_SERVER_ERROR.into_response())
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
