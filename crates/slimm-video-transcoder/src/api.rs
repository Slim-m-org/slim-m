// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the server asks, over a private connection with a shared secret:
//!
//! - `GET /v1/ready?size=123`: 204 when a video of so many bytes can come now, and otherwise what
//!   the posts would answer. The server asks this first, because an answer in the middle of a large
//!   body can get lost.
//! - `POST /v1/measure`: the video as the body, `{"saves":..,"error":..,"millis":..}` back.
//! - `POST /v1/shrink`: the video as the body; 200 with the smaller one and its `x-sha256`, or 204
//!   when it stays for good.
//!
//! Both posts answer 413 when this container has no room for the video, 422 when it cannot be read,
//! and 503 while another one is worked on. Whoever hangs up ends the work.

use std::io;
use std::path::Path;
use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::Context;
use axum::body::Body;
use axum::extract::{Request, State};
use axum::http::{HeaderMap, StatusCode, Uri, header};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use futures_util::StreamExt;
use sha2::{Digest, Sha256};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio_util::io::ReaderStream;

use crate::check::{self, Refusal};
use crate::config::Config;
use crate::engine::Engine;
use crate::job::{Desk, IN, Job, OUT};
use crate::measure::{Estimate, measure};
use crate::probe::probe;
use crate::rules::{self, Video};
use crate::{cage, room};

pub struct Transcoder {
    config: Config,
    engine: Engine,
    desk: Desk,
}

/// An answer without a video.
enum No {
    Secret,
    Length,
    Room(&'static str),
    Busy,
    Refused(Refusal),
    Cut,
    Own(anyhow::Error),
}

impl From<Refusal> for No {
    fn from(why: Refusal) -> Self {
        Self::Refused(why)
    }
}

impl From<anyhow::Error> for No {
    fn from(err: anyhow::Error) -> Self {
        Self::Own(err)
    }
}

impl From<io::Error> for No {
    fn from(err: io::Error) -> Self {
        Self::Own(err.into())
    }
}

impl IntoResponse for No {
    fn into_response(self) -> Response {
        let status = match self {
            Self::Secret => StatusCode::UNAUTHORIZED,
            Self::Length => StatusCode::LENGTH_REQUIRED,
            Self::Room(what) => {
                tracing::warn!(
                    "a video stays, because this container has too little {what} for it"
                );
                StatusCode::PAYLOAD_TOO_LARGE
            }
            Self::Busy => StatusCode::SERVICE_UNAVAILABLE,
            Self::Refused(Refusal::Stays(why)) => {
                tracing::info!(%why, "a video stays");
                StatusCode::NO_CONTENT
            }
            Self::Refused(Refusal::Broken(why)) => {
                tracing::warn!(%why, "a video stays, because it could not be made smaller");
                StatusCode::UNPROCESSABLE_ENTITY
            }
            Self::Cut => StatusCode::BAD_REQUEST,
            Self::Own(err) => {
                tracing::error!(error = ?err, "the transcoder failed");
                StatusCode::INTERNAL_SERVER_ERROR
            }
        };
        status.into_response()
    }
}

pub async fn router(config: Config) -> anyhow::Result<Router> {
    let desk =
        Desk::new(&config.work).with_context(|| format!("cannot use {}", config.work.display()))?;
    let engine = Engine::find(&config).await?;
    tracing::info!(
        with = engine.name(),
        memory_mb = room::memory() / 1_000_000,
        hides_files = cage::hides_files(),
        "videos are made smaller"
    );
    let transcoder = Transcoder {
        config,
        engine,
        desk,
    };
    Ok(Router::new()
        .route("/healthz", get(|| async { StatusCode::NO_CONTENT }))
        .route("/v1/ready", get(ready))
        .route("/v1/measure", post(measured))
        .route("/v1/shrink", post(shrunk))
        .with_state(Arc::new(transcoder)))
}

async fn ready(
    State(transcoder): State<Arc<Transcoder>>,
    uri: Uri,
    headers: HeaderMap,
) -> Result<StatusCode, No> {
    transcoder.admit(&headers)?;
    let size = uri.query().and_then(|it| it.strip_prefix("size="));
    let size = size.and_then(|it| it.parse().ok()).ok_or(No::Length)?;
    transcoder.has_room(size)?;
    transcoder.desk.begin()?.ok_or(No::Busy)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn measured(
    State(transcoder): State<Arc<Transcoder>>,
    request: Request,
) -> Result<Json<Estimate>, No> {
    let began = Instant::now();
    let (job, size) = transcoder.receive(request).await?;
    let own = |took: Duration| took.as_millis() as u64;
    let video = match transcoder.look(job.dir(), size).await {
        Ok(video) => video,
        // Finding that out is what it takes later too.
        Err(No::Refused(Refusal::Stays(_))) => {
            return Ok(Json(Estimate {
                millis: own(began.elapsed()),
                ..Estimate::default()
            }));
        }
        Err(no) => return Err(no),
    };
    let before = began.elapsed() + transcoder.engine.start() * 3;
    let measured = measure(
        &transcoder.config,
        &transcoder.engine,
        job.dir(),
        &video,
        size,
    )
    .await;
    let mut estimate = measured?;
    estimate.millis += own(before);
    tracing::info!(
        size,
        saves = estimate.saves,
        seconds = estimate.millis / 1000,
        "a video was tried"
    );
    Ok(Json(estimate))
}

async fn shrunk(
    State(transcoder): State<Arc<Transcoder>>,
    request: Request,
) -> Result<Response, No> {
    let began = Instant::now();
    let (job, size) = transcoder.receive(request).await?;
    let video = transcoder.look(job.dir(), size).await?;
    check::shrink(
        &transcoder.config,
        &transcoder.engine,
        job.dir(),
        &video,
        size,
    )
    .await?;
    let out = job.dir().join(OUT);
    let digest = digest(&out).await?;
    let out = tokio::fs::File::open(&out).await?;
    let now = out.metadata().await?.len();
    tracing::info!(size, now, took = ?began.elapsed(), "a video got smaller");
    // The folder stays until the last byte is on its way.
    let body = ReaderStream::with_capacity(out, 64 * 1024).map(move |bytes| {
        let _still_here = &job;
        bytes
    });
    let headers = [
        (header::CONTENT_TYPE.as_str(), "video/mp4".to_owned()),
        (header::CONTENT_LENGTH.as_str(), now.to_string()),
        ("x-sha256", digest),
    ];
    Ok((headers, Body::from_stream(body)).into_response())
}

impl Transcoder {
    fn admit(&self, headers: &HeaderMap) -> Result<(), No> {
        let said = headers.get(header::AUTHORIZATION);
        let said = said.and_then(|it| it.as_bytes().strip_prefix(b"Bearer "));
        // Digests, so that the time taken tells nothing of the secret.
        let is_right = said.is_some_and(|said| {
            Sha256::digest(said) == Sha256::digest(self.config.secret.as_bytes())
        });
        is_right.then_some(()).ok_or(No::Secret)
    }

    /// For a file of `size` bytes, whatever is in it.
    fn has_room(&self, size: u64) -> Result<(), No> {
        if !room::has_place(&self.config.work, size)? {
            return Err(No::Room("place"));
        }
        match room::has_memory(&self.config.work, size, 0)? {
            true => Ok(()),
            false => Err(No::Room("memory")),
        }
    }

    /// Takes the body as the one video to work on. Its length.
    async fn receive(&self, request: Request) -> Result<(Job, u64), No> {
        self.admit(request.headers())?;
        let size = request.headers().get(header::CONTENT_LENGTH);
        let size = size.and_then(|it| it.to_str().ok()?.parse::<u64>().ok());
        let size = size.ok_or(No::Length)?;
        self.has_room(size)?;
        let job = self.desk.begin()?.ok_or(No::Busy)?;
        let mut file = tokio::fs::File::create(job.dir().join(IN)).await?;
        let mut body = request.into_body().into_data_stream();
        let mut received = 0;
        while let Some(bytes) = body.next().await {
            let bytes = bytes.map_err(|_| No::Cut)?;
            received += bytes.len() as u64;
            if received > size {
                return Err(No::Cut);
            }
            file.write_all(&bytes).await?;
        }
        file.flush().await?;
        match received == size {
            true => Ok((job, size)),
            false => Err(No::Cut),
        }
    }

    /// The video, when it is one to be made smaller and there is the memory for it.
    async fn look(&self, dir: &Path, size: u64) -> Result<Video, No> {
        let probed = probe(&self.config, dir, IN).await.map_err(Refusal::from)?;
        let video = rules::read(&probed).map_err(Refusal::from)?;
        rules::is_large(&video).map_err(Refusal::from)?;
        match room::has_memory(&self.config.work, size, video.pixels())? {
            true => Ok(video),
            false => Err(No::Room("memory")),
        }
    }
}

async fn digest(path: &Path) -> io::Result<String> {
    let mut file = tokio::fs::File::open(path).await?;
    let mut hasher = Sha256::new();
    let mut buffer = vec![0; 256 * 1024];
    loop {
        match file.read(&mut buffer).await? {
            0 => break,
            read => hasher.update(&buffer[..read]),
        }
    }
    Ok(hasher
        .finalize()
        .iter()
        .map(|it| format!("{it:02x}"))
        .collect())
}
