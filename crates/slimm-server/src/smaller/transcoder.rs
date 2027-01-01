// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The optional program beside the server that makes videos smaller. It is sent one plain file at a
//! time and never a key; crates/slimm-video-transcoder has the other end and what its answers mean.

use std::io;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use reqwest::{Body, Client, Method, RequestBuilder, Response, StatusCode, header};
use tokio_util::io::ReaderStream;

use crate::lazy_client::LazyClient;
use crate::media::BlobRef;

/// How long it may take to say that it is there.
const READY: Duration = Duration::from_secs(5);
const STILL_THERE: Duration = Duration::from_secs(30);
const PIECE: usize = 64 * 1024;

/// Where the video transcoder is, if there is one.
#[derive(Clone)]
pub struct VideoTranscoder(Option<Arc<At>>);

struct At {
    url: String,
    secret: String,
    http: LazyClient,
    is_away: AtomicBool,
}

/// What came of a file that the transcoder was asked about.
pub(super) enum Said {
    Done(Response),
    /// Nothing to gain, for good.
    Stays,
    /// It cannot read this file, or has no room for one like it.
    Refuses,
    /// It does not answer, or is at another file.
    Away,
    /// It went away while it was at this file.
    BrokeOff,
}

impl VideoTranscoder {
    /// `settings`: its address and the secret it asks for.
    pub fn new(settings: Option<(String, String)>) -> Self {
        Self(settings.map(|(url, secret)| {
            let build = || {
                let client = Client::builder()
                    .connect_timeout(READY)
                    // A video takes hours in which nothing is said.
                    .tcp_keepalive(STILL_THERE)
                    .redirect(reqwest::redirect::Policy::none())
                    // Nobody in between may see a plain file.
                    .no_proxy();
                client.build().expect("an HTTP client builds")
            };
            Arc::new(At {
                url,
                secret,
                http: LazyClient::new(build),
                is_away: AtomicBool::new(false),
            })
        }))
    }

    /// Whether the operator set one up.
    pub(crate) fn is_set(&self) -> bool {
        self.0.is_some()
    }

    /// Whether it did not answer when it was last needed.
    pub(crate) fn is_away(&self) -> bool {
        (self.0.as_ref()).is_none_or(|at| at.is_away.load(Ordering::Relaxed))
    }

    /// Sends it a video of `size` bytes, to `measure` or to `shrink`. Whoever drops this ends its work.
    pub(super) async fn ask(&self, what: &str, video: &BlobRef, size: u64) -> io::Result<Said> {
        let Some(at) = &self.0 else {
            return Ok(Said::Away);
        };
        // Asked first, because an answer in the middle of a large file can get lost.
        let ready = at.request(Method::GET, &format!("ready?size={size}"));
        let ready = ready.timeout(READY).send().await;
        let ready = ready.map(|answer| answer.status());
        let is_there = matches!(
            ready,
            Ok(StatusCode::NO_CONTENT | StatusCode::PAYLOAD_TOO_LARGE)
        );
        if at.is_away.swap(!is_there, Ordering::Relaxed) == is_there {
            tracing::warn!(
                ?ready,
                is_there,
                "whether the video transcoder is ready has changed"
            );
        }
        match ready {
            Ok(StatusCode::NO_CONTENT) => {}
            Ok(StatusCode::PAYLOAD_TOO_LARGE) => return Ok(Said::Refuses),
            _ => return Ok(Said::Away),
        }
        let video = ReaderStream::with_capacity(video.open().await?, PIECE);
        let sent = at.request(Method::POST, what);
        let sent = sent.header(header::CONTENT_LENGTH, size);
        let answer = match sent.body(Body::wrap_stream(video)).send().await {
            Ok(answer) => answer,
            Err(_) => return Ok(Said::BrokeOff),
        };
        Ok(match answer.status() {
            StatusCode::OK => Said::Done(answer),
            StatusCode::NO_CONTENT => Said::Stays,
            StatusCode::PAYLOAD_TOO_LARGE | StatusCode::UNPROCESSABLE_ENTITY => Said::Refuses,
            StatusCode::SERVICE_UNAVAILABLE => Said::Away,
            _ => Said::BrokeOff,
        })
    }
}

impl At {
    fn request(&self, method: Method, what: &str) -> RequestBuilder {
        let url = format!("{}/v1/{what}", self.url.trim_end_matches('/'));
        self.http.request(method, url).bearer_auth(&self.secret)
    }
}
