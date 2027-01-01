// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A stand-in for the video transcoder: it answers as the real one would, and does nothing to a video
//! but make it shorter.

use std::collections::VecDeque;
use std::net::SocketAddr;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::Router;
use axum::body::{Body, Bytes};
use axum::extract::{DefaultBodyLimit, State};
use axum::http::{HeaderMap, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use sha2::{Digest, Sha256};
use slimm_server::media::to_hex;
use slimm_server::smaller::VideoTranscoder;
use tokio::task::JoinHandle;

const SECRET: &str = "a secret of at least 32 characters";

/// What it does with a video.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Act {
    Smaller,
    Stays,
    Broken,
    /// It says before that it has no room.
    NoRoom,
    /// It goes away in the middle.
    Vanish,
    /// It goes away while it tries a video, and does not come back.
    Leave,
    /// It works for longer than any test.
    Slow,
    WrongDigest,
    /// Its answer is no video, or no numbers.
    Rubbish,
    /// More than three quarters of what came.
    HardlySmaller,
}

#[derive(Default)]
struct Seen {
    /// Taken one after the other; without any it makes videos smaller.
    acts: Mutex<VecDeque<Act>>,
    /// The digest of every video it was sent, and what for.
    sent: Mutex<Vec<(&'static str, String)>>,
    at_work: AtomicUsize,
    has_left: AtomicBool,
}

pub struct FakeTranscoder {
    pub addr: SocketAddr,
    seen: Arc<Seen>,
    serving: JoinHandle<()>,
}

/// Counts whoever works, until they are done or nobody waits for them any more.
struct AtWork(Arc<Seen>);

impl AtWork {
    fn new(seen: &Arc<Seen>) -> Self {
        seen.at_work.fetch_add(1, Ordering::SeqCst);
        Self(seen.clone())
    }
}

impl Drop for AtWork {
    fn drop(&mut self) {
        self.0.at_work.fetch_sub(1, Ordering::SeqCst);
    }
}

/// A video as far as a server looks at it, that is its own.
pub fn video(number: u8, bytes: usize) -> Vec<u8> {
    let mut video = b"\x00\x00\x00\x18ftypisom\x00\x00\x02\x00isomiso2".to_vec();
    video.resize(bytes, number);
    video
}

/// What the transcoder makes of it.
pub fn smaller(video: &[u8]) -> Vec<u8> {
    let mut small = video[..video.len() / 3].to_vec();
    small.extend_from_slice(b"\x00\x00\x00\x10freeslim-end");
    small
}

impl FakeTranscoder {
    pub async fn start(acts: &[Act]) -> Self {
        Self::start_at("127.0.0.1:0".parse().unwrap(), acts).await
    }

    pub async fn start_at(addr: SocketAddr, acts: &[Act]) -> Self {
        let seen = Arc::new(Seen {
            acts: Mutex::new(acts.iter().copied().collect()),
            ..Seen::default()
        });
        let app = Router::new()
            .route("/v1/ready", get(ready))
            .route("/v1/measure", post(measure))
            .route("/v1/shrink", post(shrink))
            .layer(DefaultBodyLimit::disable())
            .with_state(seen.clone());
        let listener = tokio::net::TcpListener::bind(addr).await.unwrap();
        let addr = listener.local_addr().unwrap();
        let serving = tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        Self {
            addr,
            seen,
            serving,
        }
    }

    pub fn transcoder(&self) -> VideoTranscoder {
        transcoder_at(self.addr)
    }

    /// What it does with the next video after those before.
    pub fn next(&self, act: Act) {
        self.seen.acts.lock().unwrap().push_back(act);
    }

    pub fn at_work(&self) -> usize {
        self.seen.at_work.load(Ordering::SeqCst)
    }

    /// The videos it was sent to make smaller.
    pub fn shrunk(&self) -> Vec<String> {
        let sent = self.seen.sent.lock().unwrap();
        let shrunk = sent.iter().filter(|(what, _)| *what == "shrink");
        shrunk.map(|(_, digest)| digest.clone()).collect()
    }
}

impl Drop for FakeTranscoder {
    fn drop(&mut self) {
        self.serving.abort();
    }
}

pub fn transcoder_at(addr: SocketAddr) -> VideoTranscoder {
    VideoTranscoder::new(Some((format!("http://{addr}/"), SECRET.to_owned())))
}

fn is_allowed(headers: &HeaderMap) -> bool {
    headers[header::AUTHORIZATION] == format!("Bearer {SECRET}")
}

async fn ready(State(seen): State<Arc<Seen>>, headers: HeaderMap) -> StatusCode {
    let mut acts = seen.acts.lock().unwrap();
    if !is_allowed(&headers) {
        return StatusCode::UNAUTHORIZED;
    }
    if seen.has_left.load(Ordering::SeqCst) {
        return StatusCode::SERVICE_UNAVAILABLE;
    }
    match acts.pop_front_if(|act| *act == Act::NoRoom) {
        Some(_) => StatusCode::PAYLOAD_TOO_LARGE,
        None => StatusCode::NO_CONTENT,
    }
}

fn take(seen: &Seen, what: &'static str, video: &Bytes) {
    let digest = to_hex(&Sha256::digest(video));
    seen.sent.lock().unwrap().push((what, digest));
}

/// Says that two thirds would go, and that it takes two seconds.
async fn measure(State(seen): State<Arc<Seen>>, video: Bytes) -> Response {
    take(&seen, "measure", &video);
    let act = seen.acts.lock().unwrap().pop_front();
    match act {
        Some(Act::Broken) => StatusCode::UNPROCESSABLE_ENTITY.into_response(),
        Some(Act::Vanish) => panic!("it goes away"),
        Some(Act::Leave) => {
            seen.has_left.store(true, Ordering::SeqCst);
            panic!("it goes away")
        }
        Some(Act::Rubbish) => "<html>".into_response(),
        _ => {
            let saves = video.len() - smaller(&video).len();
            let said = serde_json::json!({"saves": saves, "error": 100, "millis": 2000});
            axum::Json(said).into_response()
        }
    }
}

async fn shrink(State(seen): State<Arc<Seen>>, headers: HeaderMap, video: Bytes) -> Response {
    let _at_work = AtWork::new(&seen);
    assert!(is_allowed(&headers));
    take(&seen, "shrink", &video);
    let act = seen.acts.lock().unwrap().pop_front();
    let mut small = smaller(&video);
    let mut digest = to_hex(&Sha256::digest(&small));
    match act.unwrap_or(Act::Smaller) {
        Act::Smaller | Act::NoRoom => {}
        Act::Stays => return StatusCode::NO_CONTENT.into_response(),
        Act::Broken => return StatusCode::UNPROCESSABLE_ENTITY.into_response(),
        Act::Vanish | Act::Leave => panic!("it goes away"),
        Act::Slow => tokio::time::sleep(Duration::from_secs(600)).await,
        Act::WrongDigest => digest = to_hex(&[7; 32]),
        Act::Rubbish => {
            small = b"<html>".repeat(100);
            digest = to_hex(&Sha256::digest(&small));
        }
        Act::HardlySmaller => {
            small = video[..video.len() / 5 * 4].to_vec();
            digest = to_hex(&Sha256::digest(&small));
        }
    }
    ([("x-sha256", digest)], Body::from(small)).into_response()
}
