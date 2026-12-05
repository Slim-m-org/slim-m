// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Resumable attachment uploads: open a session, send ordered parts, then
//! complete it into an ordinary attachment. Exists because a reverse proxy
//! caps one request's body (Cloudflare at 100 MB), so a single-request
//! upload of a large file fails before slim-m sees it.
//!
//! The checks `POST /attachments` runs (ATTACH_FILES, the size ceiling, the
//! deployment's room, the type sniff) run here too: the first three when the
//! session opens and again on completion, the sniff on completion, over the
//! same leading bytes. Storage is [`crate::media::Uploads`].

use axum::Router;
use axum::body::Body;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use super::AppState;
use super::attachments::{effective_attachment_max, sniffable};
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, Query, UPLOAD, WRITE};
use super::message_dto::AttachmentDto;
use super::messages::parse_uuid;
use super::storage_room::{ensure_room, reserve_room};
use super::upload_errors::{body_cut, storage_error};
use crate::ids::{ChannelId, UserId};
use crate::media::{
    self, AppendError, MAX_OPEN_SESSIONS_PER_USER, Opened, UPLOAD_PART_MAX_BYTES,
    UPLOAD_SESSION_TTL, UploadMeta,
};
use crate::permissions::Permissions;
use crate::store::{AttachmentSummary, now_ms};

/// Mounted beside `POST /attachments`, outside the total-time request timeout.
pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/attachments/uploads", post(create))
        .route(
            "/attachments/uploads/{upload_id}",
            get(status).put(append).delete(discard),
        )
        .route("/attachments/uploads/{upload_id}/complete", post(complete))
}

#[derive(Deserialize)]
struct CreateRequest {
    /// The client's own id for the session, so a repeated create finds it; see [`create`].
    #[serde(default)]
    id: Option<String>,
    filename: Option<String>,
    size: u64,
    /// Where the file is headed; see [`may_attach`].
    #[serde(default)]
    channel_id: Option<String>,
}

#[derive(Serialize)]
struct UploadSessionDto {
    id: String,
    size: u64,
    /// Bytes received so far; the next part starts here.
    offset: u64,
    part_max_bytes: u64,
    expires_at: i64,
}

impl UploadSessionDto {
    fn new(id: Uuid, meta: &UploadMeta, offset: u64) -> Self {
        Self {
            id: id.to_string(),
            size: meta.size,
            offset,
            part_max_bytes: UPLOAD_PART_MAX_BYTES,
            expires_at: meta.created_at + UPLOAD_SESSION_TTL.as_millis() as i64,
        }
    }
}

#[derive(Deserialize)]
struct AppendParams {
    offset: u64,
}

/// What an upload headed for a named channel needs there.
const IN_A_CHANNEL: Permissions = Permissions::VIEW_CHANNEL.union(Permissions::ATTACH_FILES);

/// ATTACH_FILES in `channel` when the client names where the file is headed,
/// so a channel overwrite granting it counts; deployment-wide otherwise. A named
/// channel must be one the caller can see, so a hidden one answers like none at all.
pub(super) async fn may_attach(
    state: &AppState,
    user_id: UserId,
    channel: Option<&str>,
) -> Result<(), ApiError> {
    let allowed = match channel {
        Some(raw) => {
            let channel_id = ChannelId(parse_uuid(raw)?);
            state
                .store
                .has_permission(user_id, channel_id, IN_A_CHANNEL)
                .await?
        }
        None => state
            .store
            .base_permissions(user_id)
            .await?
            .contains(Permissions::ATTACH_FILES),
    };
    if allowed {
        let channel = channel.and_then(|raw| uuid::Uuid::parse_str(raw).ok().map(ChannelId));
        super::module_hooks::check_permission(
            state,
            user_id,
            (super::module_hooks::Action::AttachmentUpload, channel),
        )
        .await
    } else {
        Err(ApiError::Forbidden)
    }
}

#[derive(Deserialize)]
struct CompleteParams {
    #[serde(default)]
    channel_id: Option<String>,
}

/// Charged to the upload budget once per file; the parts ride the write budget.
///
/// Idempotent by the client's `id`: a create whose answer was lost and is sent again answers with
/// the session the first one opened, so a retry on a slow link never leaves a second one holding
/// the member's open-session cap.
async fn create(
    AuthedLimited(ctx): AuthedLimited<UPLOAD>,
    State(state): State<AppState>,
    Json(req): Json<CreateRequest>,
) -> Result<(StatusCode, Json<UploadSessionDto>), ApiError> {
    may_attach(&state, ctx.user_id, req.channel_id.as_deref()).await?;
    if req.size == 0 {
        return Err(ApiError::BadRequest("attachment is empty"));
    }
    if req.size > effective_attachment_max(&state).await? {
        return Err(ApiError::PayloadTooLarge);
    }
    let id = match req.id.as_deref() {
        Some(raw) => parse_uuid(raw)?,
        None => Uuid::now_v7(),
    };
    let user = ctx.user_id.0.to_string();
    let uploads = state.media.uploads();
    // A repeat is answered before the room and cap checks, which the first attempt already passed.
    if let Some((existing, held)) = uploads.status(id).await.map_err(io_error)? {
        return replayed(id, &existing, held, (&user, req.size));
    }
    let gate = state.media.admission_gate().await;
    ensure_room(&state, i64::try_from(req.size).unwrap_or(i64::MAX), None).await?;
    if uploads
        .open_sessions_for(user.clone(), now_ms())
        .await
        .map_err(io_error)?
        >= MAX_OPEN_SESSIONS_PER_USER
    {
        return Err(ApiError::TooManyRequests);
    }
    let meta = UploadMeta {
        user_id: user.clone(),
        filename: media::sanitize_display_filename(req.filename.as_deref().unwrap_or("file")),
        size: req.size,
        created_at: now_ms(),
    };
    let session = match uploads.open(id, meta.clone()).await {
        Ok(Opened::Created) => UploadSessionDto::new(id, &meta, 0),
        Ok(Opened::Existing(existing, held)) => {
            return replayed(id, &existing, held, (&user, req.size));
        }
        Err(AppendError::Busy) => return Err(ApiError::Conflict("this upload is still opening")),
        Err(AppendError::Io(err)) => return Err(io_error(err)),
        Err(_) => return Err(ApiError::Internal),
    };
    drop(gate);
    Ok((StatusCode::CREATED, Json(session)))
}

/// The answer to a create whose id is already open: the same session when it is this member's
/// and this size, so the repeat reads exactly as the first answer did.
fn replayed(
    id: Uuid,
    existing: &UploadMeta,
    held: u64,
    (user, size): (&str, u64),
) -> Result<(StatusCode, Json<UploadSessionDto>), ApiError> {
    if existing.user_id != user || existing.size != size {
        return Err(ApiError::BadRequest("that upload id is already in use"));
    }
    Ok((
        StatusCode::CREATED,
        Json(UploadSessionDto::new(id, existing, held)),
    ))
}

/// Where to resume after a dropped part.
async fn status(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(upload_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<UploadSessionDto>, ApiError> {
    let (id, meta, offset) = owned_session(&state, ctx.user_id, &upload_id).await?;
    Ok(Json(UploadSessionDto::new(id, &meta, offset)))
}

/// A part that does not start where the data ends is a 409, so a client
/// re-reads the offset rather than writing a byte twice.
async fn append(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(upload_id): Path<String>,
    Query(params): Query<AppendParams>,
    State(state): State<AppState>,
    body: Body,
) -> Result<Json<UploadSessionDto>, ApiError> {
    let (id, meta, _) = owned_session(&state, ctx.user_id, &upload_id).await?;
    let offset = state
        .media
        .uploads()
        .append(id, params.offset, body.into_data_stream())
        .await
        .map_err(|err| match err {
            AppendError::Missing => ApiError::NotFound("upload not found"),
            AppendError::Busy => ApiError::Conflict("another part is still uploading"),
            AppendError::OffsetMismatch(_) => {
                ApiError::Conflict("part does not start at the upload's offset")
            }
            AppendError::TooLarge => ApiError::PayloadTooLarge,
            AppendError::Body => body_cut(),
            AppendError::Io(err) => io_error(err),
        })?;
    Ok(Json(UploadSessionDto::new(id, &meta, offset)))
}

/// Hashes the assembled file and stores it as an attachment, exactly as
/// `POST /attachments` would have. A repeated call after a lost response
/// answers with the attachment the first one made.
async fn complete(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(upload_id): Path<String>,
    Query(params): Query<CompleteParams>,
    State(state): State<AppState>,
) -> Result<(StatusCode, Json<AttachmentDto>), ApiError> {
    let (id, meta, offset) = match owned_session(&state, ctx.user_id, &upload_id).await {
        Ok(session) => session,
        Err(missing) => return replay_completed(&state, ctx.user_id, &upload_id, missing).await,
    };
    may_attach(&state, ctx.user_id, params.channel_id.as_deref()).await?;
    if meta.size > effective_attachment_max(&state).await? {
        state.media.uploads().discard(id).await.map_err(io_error)?;
        return Err(ApiError::PayloadTooLarge);
    }
    if offset != meta.size {
        return Err(ApiError::Conflict("upload is not complete"));
    }
    let summary = store_completed(&state, ctx.user_id, (id, meta)).await?;
    state
        .media
        .uploads()
        .remember_completed(id, ctx.user_id.0.to_string(), summary.id.clone());
    Ok((StatusCode::CREATED, Json(AttachmentDto::from(summary))))
}

/// The attachment a finished session became, when `upload_id` is one that just finished.
async fn replay_completed(
    state: &AppState,
    user_id: UserId,
    upload_id: &str,
    missing: ApiError,
) -> Result<(StatusCode, Json<AttachmentDto>), ApiError> {
    let found = Uuid::parse_str(upload_id)
        .ok()
        .and_then(|id| {
            state
                .media
                .uploads()
                .completed_attachment(id, &user_id.0.to_string())
        })
        .and_then(|hex| media::from_hex(&hex));
    let Some(sha256) = found else {
        return Err(missing);
    };
    match state.store.attachment_summary(&sha256).await? {
        Some(summary) => Ok((StatusCode::CREATED, Json(AttachmentDto::from(summary)))),
        None => Err(missing),
    }
}

async fn store_completed(
    state: &AppState,
    user_id: UserId,
    (id, meta): (Uuid, UploadMeta),
) -> Result<AttachmentSummary, ApiError> {
    let uploads = state.media.uploads();
    let finished = uploads
        .finish(id)
        .await
        .map_err(|err| match err {
            AppendError::Busy => ApiError::Conflict("another part is still uploading"),
            AppendError::Io(err) => io_error(err),
            _ => ApiError::Internal,
        })?
        .ok_or(ApiError::Conflict("upload is not complete"))?;
    let content_type = media::attachment_content_type(sniffable(&finished.sniff_prefix));
    let size = i64::try_from(finished.size).unwrap_or(i64::MAX);
    // A refusal leaves the session in place, so the client can complete it again once there is room.
    let mut reservation = reserve_room(state, size, Some(id)).await?;
    if let Some(replacement) = super::attachment_compress::prepare(
        state,
        &uploads.received(id),
        finished.size,
        &finished.sniff_prefix,
        &meta.filename,
    )
    .await?
    {
        let received = super::attachment_compress::Received::Session(uploads.clone(), id);
        drop(std::mem::replace(
            &mut reservation,
            media::Reservation::none(),
        ));
        return replacement.store(state, user_id, received).await;
    }
    // Bytes before the metadata row, the same order `POST /attachments` keeps.
    let placing = state.media.blob_guard().await;
    uploads
        .place(id, &finished.hex_id)
        .await
        .map_err(io_error)?;
    let sha256 =
        media::from_hex(&finished.hex_id).expect("a hex id from sha256 is well-formed hex");
    state
        .store
        .store_attachment(&sha256, size, content_type, &meta.filename, Some(user_id))
        .await?;
    drop(placing);
    drop(reservation);
    state.media.prewarm_preview(&finished.hex_id, content_type);
    Ok(AttachmentSummary {
        id: finished.hex_id,
        filename: meta.filename,
        content_type: content_type.to_owned(),
        size,
        spoiler: false,
        voice: None,
        transcript: None,
        original: None,
    })
}

async fn discard(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(upload_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let (id, _, _) = owned_session(&state, ctx.user_id, &upload_id).await?;
    state.media.uploads().discard(id).await.map_err(io_error)?;
    Ok(StatusCode::NO_CONTENT)
}

/// Someone else's session reads as missing, the same collapse attachments use.
async fn owned_session(
    state: &AppState,
    user_id: UserId,
    upload_id: &str,
) -> Result<(Uuid, UploadMeta, u64), ApiError> {
    let not_found = ApiError::NotFound("upload not found");
    let Ok(id) = Uuid::parse_str(upload_id) else {
        return Err(not_found);
    };
    match state.media.uploads().status(id).await.map_err(io_error)? {
        Some((meta, offset)) if meta.user_id == user_id.0.to_string() => Ok((id, meta, offset)),
        _ => Err(not_found),
    }
}

fn io_error(err: std::io::Error) -> ApiError {
    storage_error(err, "upload session storage failed")
}
