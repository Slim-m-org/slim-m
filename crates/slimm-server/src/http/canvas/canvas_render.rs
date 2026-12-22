// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /channels/{channel_id}/canvas/render`: a picture of a board region as SVG or PNG (decision 0147).

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, LazyLock};
use std::time::{Duration, Instant};

use axum::Router;
use axum::extract::{Path, State};
use axum::http::{HeaderMap, HeaderValue, StatusCode, header};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use serde::Deserialize;
use tokio::sync::{OwnedSemaphorePermit, Semaphore};

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{AuthedLimited, CANVAS_RENDER, Query};
use super::super::messages::parse_uuid;
use super::super::panic_guard::spawn_blocking_contained;
use super::canvas_write::canvas_read_access;
use crate::canvas_render::budget::Cancel;
use crate::canvas_render::plan::{self, Refusal};
use crate::canvas_render::scene::{self, Picture, Scene};
use crate::canvas_render::{MAX_OBJECTS, MAX_OFF_REGION_ENDS, RENDER_VERSION, raster, svg};
use crate::ids::{ChannelId, UserId};
use crate::media::preview::{Preview, Variant, bucket_for};
use crate::media::{self, Motion, check_image};
use crate::store::{CanvasObject, Rect, ViewportQuery};

/// How many renders run at once in the whole process.
const CONCURRENT_RENDERS: usize = 2;
const DEFAULT_DEADLINE: Duration = Duration::from_secs(2);
/// How long fetching the board's pictures may take before the rest are drawn as boxes.
const PICTURE_BUDGET: Duration = Duration::from_secs(3);
const MAX_PICTURES: usize = 48;
/// The most bytes one embedded picture may be.
const MAX_PICTURE_BYTES: u64 = 1_500_000;
const MAX_PICTURE_SIDE: u32 = 4_096;
/// The most picture bytes one render holds, about what the SVG cap can embed after base64.
const MAX_PICTURE_TOTAL: usize = 6_000_000;

static SLOTS: LazyLock<Arc<Semaphore>> =
    LazyLock::new(|| Arc::new(Semaphore::new(CONCURRENT_RENDERS)));
static DEADLINE_MS: AtomicU64 = AtomicU64::new(DEFAULT_DEADLINE.as_millis() as u64);
static PICTURE_BUDGET_MS: AtomicU64 = AtomicU64::new(PICTURE_BUDGET.as_millis() as u64);

/// Sets how long fetching pictures may take, so a test of what is drawn does not race a loaded CI runner.
#[doc(hidden)]
pub fn set_picture_budget(budget: Duration) {
    PICTURE_BUDGET_MS.store(budget.as_millis() as u64, Ordering::Relaxed);
}

/// Sets how long a render may take, so a test can meet the timeout without a slow board.
#[doc(hidden)]
pub fn set_render_deadline(deadline: Duration) {
    DEADLINE_MS.store(deadline.as_millis() as u64, Ordering::Relaxed);
}

/// Holds every render slot until the guard drops, so a test can meet a busy server without racing real renders.
#[doc(hidden)]
pub fn hold_render_slots() -> impl Drop {
    let slots = SLOTS
        .clone()
        .try_acquire_many_owned(CONCURRENT_RENDERS as u32);
    slots.expect("a render slot was free to hold")
}

/// Takes every render slot if they are all free, so a test can tell a job gave its slot back.
#[doc(hidden)]
pub fn try_hold_render_slots() -> Option<impl Drop> {
    SLOTS
        .clone()
        .try_acquire_many_owned(CONCURRENT_RENDERS as u32)
        .ok()
}

pub fn routes() -> Router<AppState> {
    Router::new().route("/channels/{channel_id}/canvas/render", get(render))
}

#[derive(Deserialize)]
struct RenderParams {
    min_x: Option<f64>,
    min_y: Option<f64>,
    max_x: Option<f64>,
    max_y: Option<f64>,
    scale: Option<f64>,
    format: Option<String>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Format {
    Svg,
    Png,
}

impl Format {
    fn parse(raw: Option<&str>) -> Result<Self, ApiError> {
        match raw {
            None | Some("png") => Ok(Self::Png),
            Some("svg") => Ok(Self::Svg),
            Some(_) => Err(ApiError::BadRequest("format is svg or png")),
        }
    }

    fn content_type(self) -> &'static str {
        match self {
            Self::Svg => "image/svg+xml",
            Self::Png => "image/png",
        }
    }
}

fn refused(refusal: Refusal) -> ApiError {
    ApiError::BadRequest(refusal.message())
}

fn busy() -> ApiError {
    ApiError::Coded {
        status: StatusCode::SERVICE_UNAVAILABLE,
        message: "Boards are being drawn at the limit; retry in a second.",
        code: "canvas_render_busy",
    }
}

fn too_slow() -> ApiError {
    ApiError::Coded {
        status: StatusCode::SERVICE_UNAVAILABLE,
        message: "This region took too long to draw; ask for a smaller one or a lower scale.",
        code: "canvas_render_timeout",
    }
}

/// FNV-1a, so a tag stays the same across restarts and toolchains.
fn fingerprint(bytes: &[u8]) -> u64 {
    bytes.iter().fold(0xcbf2_9ce4_8422_2325, |hash, byte| {
        (hash ^ u64::from(*byte)).wrapping_mul(0x0100_0000_01b3)
    })
}

fn etag_of(seq: i64, view: &svg::View, format: Format) -> String {
    let key = format!(
        "{RENDER_VERSION}|{}|{}|{}|{}|{}|{}",
        view.min_x,
        view.min_y,
        view.w,
        view.h,
        view.scale,
        format.content_type()
    );
    format!("\"{seq}-{:016x}\"", fingerprint(key.as_bytes()))
}

fn matches(headers: &HeaderMap, etag: &str) -> bool {
    headers
        .get(header::IF_NONE_MATCH)
        .and_then(|v| v.to_str().ok())
        .is_some_and(|raw| {
            raw.trim() == "*"
                || raw
                    .split(',')
                    .any(|candidate| candidate.trim().trim_start_matches("W/") == etag)
        })
}

/// What the board holds in the region, read in one snapshot, and whether more was there than is drawn.
struct Read {
    latest_seq: i64,
    objects: Vec<CanvasObject>,
    ends: Vec<CanvasObject>,
    truncated: bool,
}

async fn read_board(
    state: &AppState,
    channel_id: ChannelId,
    view: &svg::View,
) -> Result<Read, ApiError> {
    let query = ViewportQuery {
        view: Rect {
            min_x: view.min_x,
            min_y: view.min_y,
            max_x: view.min_x + view.w,
            max_y: view.max_y(),
        },
        previous: None,
        after_seq: 0,
        limit: MAX_OBJECTS as i64 + 1,
    };
    let (latest_seq, mut objects) = state.store.viewport_snapshot(channel_id, &query).await?;
    let truncated = objects.len() > MAX_OBJECTS;
    if truncated {
        // The store answers bottom of the stack first, so the extra row is the lowest.
        objects.drain(0..objects.len() - MAX_OBJECTS);
    }
    let mut missing = scene::missing_ends(&objects);
    missing.truncate(MAX_OFF_REGION_ENDS);
    let (_, ends) = state
        .store
        .canvas_objects_by_ids(channel_id, &missing)
        .await?;
    Ok(Read {
        latest_seq,
        objects,
        ends,
        truncated,
    })
}

/// The preview of one picture the viewer may see, small enough to embed.
async fn picture(state: &AppState, viewer: UserId, hex: &str, wanted: u32) -> Option<Picture> {
    let sha256 = media::from_hex(hex).filter(|bytes| bytes.len() == 32)?;
    if !super::super::attachments::may_fetch(state, viewer, &sha256)
        .await
        .ok()?
    {
        return None;
    }
    let content_type = state
        .store
        .attachment_summary(&sha256)
        .await
        .ok()??
        .content_type;
    let hex = media::to_hex(&sha256);
    let original = state.media.attachment_blob(&hex);
    let variant = match content_type.as_str() {
        "image/gif" => Variant::Still,
        "image/jpeg" => Variant::Preview,
        "image/png" | "image/webp" => state.media.previews().variant_for(&original).await,
        _ => return None,
    };
    let resolved = state
        .media
        .previews()
        .resolve(&hex, &original, bucket_for(wanted), variant)
        .await
        .map_err(|err| unreadable(&hex, "preview", &err))
        .ok()?;
    let blob = match resolved {
        Preview::Derived(derived) => derived,
        Preview::Original | Preview::Deferred => original,
    };
    let mut file = blob
        .open()
        .await
        .map_err(|err| unreadable(&hex, "open", &err))
        .ok()?;
    if file.len() > MAX_PICTURE_BYTES {
        return None;
    }
    let mut bytes = Vec::new();
    tokio::io::AsyncReadExt::read_to_end(&mut file, &mut bytes)
        .await
        .map_err(|err| unreadable(&hex, "read", &err))
        .ok()?;
    let header = check_image(&bytes, Motion::AnimatedAllowed, MAX_PICTURE_SIDE)
        .map_err(|err| unreadable(&hex, "check", &err))
        .ok()?;
    Some(Picture {
        mime: header.content_type,
        bytes: bytes.into(),
        pixels: u64::from(header.width) * u64::from(header.height),
    })
}

/// A picture is drawn as a box when it cannot be read; this leaves the cause in the log.
fn unreadable(attachment: &str, stage: &str, err: &dyn std::fmt::Debug) {
    tracing::warn!(attachment, stage, error = ?err, "a canvas picture could not be read");
}

/// Every picture the objects name that the viewer may see, by attachment, and whether the caps or the time left one out.
async fn pictures(
    state: &AppState,
    viewer: UserId,
    objects: &[CanvasObject],
    scale: f64,
) -> (HashMap<String, Picture>, bool) {
    let mut found: HashMap<String, Picture> = HashMap::new();
    let mut held = 0;
    let mut skipped = false;
    let work = async {
        for object in objects.iter().filter(|o| o.kind == "image") {
            let Some(hex) = scene::image_attachments(std::slice::from_ref(object)).pop() else {
                continue;
            };
            if found.contains_key(&hex) {
                continue;
            }
            if found.len() >= MAX_PICTURES || held >= MAX_PICTURE_TOTAL {
                skipped = true;
                continue;
            }
            let wanted = (object.w.max(object.h) * scale).ceil().clamp(1.0, 4096.0) as u32;
            if let Some(picture) = picture(state, viewer, &hex, wanted).await {
                held += picture.bytes.len();
                found.insert(hex, picture);
            }
        }
    };
    let budget = Duration::from_millis(PICTURE_BUDGET_MS.load(Ordering::Relaxed));
    let timed_out = tokio::time::timeout(budget, work).await.is_err();
    (found, skipped || timed_out)
}

/// Why a drawing job ended without a picture.
enum Failed {
    Stopped,
    Raster(raster::RasterError),
}

/// Draws the scene on the blocking pool and says whether the budget cut it.
///
/// The job polls its deadline while it writes and between the objects it rasterises, and the pixels
/// it paints and decodes are budgeted so no one object runs long. The request does not wait longer than the deadline.
async fn draw(
    permit: OwnedSemaphorePermit,
    scene: Scene,
    view: svg::View,
    format: Format,
) -> Result<(Vec<u8>, bool), ApiError> {
    let deadline = Duration::from_millis(DEADLINE_MS.load(Ordering::Relaxed));
    let cancel = Arc::new(Cancel::new(Instant::now() + deadline));
    let stop = Arc::clone(&cancel);
    let job = spawn_blocking_contained(move || {
        let _permit = permit;
        let written = svg::write(&scene, &view, &cancel).map_err(|_| Failed::Stopped)?;
        cancel.check().map_err(|_| Failed::Stopped)?;
        let bytes = match format {
            Format::Svg => written.svg.into_bytes(),
            Format::Png => {
                let (width, height) = view.pixels();
                raster::png(&written.svg, width, height, &cancel).map_err(|err| match err {
                    raster::RasterError::Cancelled => Failed::Stopped,
                    other => Failed::Raster(other),
                })?
            }
        };
        Ok((bytes, written.truncated))
    });
    let outcome = tokio::time::timeout(deadline, job).await;
    stop.stop();
    match outcome {
        Err(_) | Ok(Ok(Err(Failed::Stopped))) => Err(too_slow()),
        Ok(Err(_panicked)) => Err(ApiError::Internal),
        Ok(Ok(Err(Failed::Raster(err)))) => {
            tracing::error!(error = ?err, "canvas render failed");
            Err(ApiError::Internal)
        }
        Ok(Ok(Ok(done))) => Ok(done),
    }
}

fn with_headers(mut response: Response, etag: &str, view: &svg::View, seq: i64) -> Response {
    let headers = response.headers_mut();
    let mut set = |name: &'static str, value: String| {
        if let Ok(value) = HeaderValue::from_str(&value) {
            headers.insert(header::HeaderName::from_static(name), value);
        }
    };
    set("etag", etag.to_owned());
    set(
        "cache-control",
        "private, max-age=0, must-revalidate".to_owned(),
    );
    set("x-canvas-seq", seq.to_string());
    set("x-canvas-scale", view.scale.to_string());
    set(
        "x-canvas-region",
        format!(
            "{},{},{},{}",
            view.min_x,
            view.min_y,
            view.min_x + view.w,
            view.max_y()
        ),
    );
    response
}

async fn render(
    AuthedLimited(ctx): AuthedLimited<CANVAS_RENDER>,
    Path(channel_id): Path<String>,
    Query(params): Query<RenderParams>,
    State(state): State<AppState>,
    request_headers: HeaderMap,
) -> Result<Response, ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    canvas_read_access(&state, ctx.user_id, channel_id).await?;
    let format = Format::parse(params.format.as_deref())?;
    let region = [params.min_x, params.min_y, params.max_x, params.max_y];
    let view = plan::plan(region, params.scale).map_err(refused)?;

    let seq = state.store.canvas_latest_seq(channel_id).await?;
    let tag = etag_of(seq, &view, format);
    if matches(&request_headers, &tag) {
        return Ok(with_headers(
            StatusCode::NOT_MODIFIED.into_response(),
            &tag,
            &view,
            seq,
        ));
    }
    let permit = SLOTS.clone().try_acquire_owned().map_err(|_| busy())?;
    let read = read_board(&state, channel_id, &view).await?;
    let (pictures, skipped) = pictures(&state, ctx.user_id, &read.objects, view.scale).await;
    let scene = Scene::build(&read.objects, &read.ends, &pictures);
    let (bytes, cut) = draw(permit, scene, view, format).await?;

    let mut response = ([(header::CONTENT_TYPE, format.content_type())], bytes).into_response();
    if read.truncated || cut || skipped {
        response
            .headers_mut()
            .insert("x-canvas-truncated", HeaderValue::from_static("true"));
    }
    let tag = etag_of(read.latest_seq, &view, format);
    Ok(with_headers(response, &tag, &view, read.latest_seq))
}
