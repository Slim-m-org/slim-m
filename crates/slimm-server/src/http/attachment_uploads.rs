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

use std::io;

use super::AppState;
use super::attachment_voice::{VoiceFields, must_be_audio};
use super::attachments::sniffable;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, Query, UPLOAD, WRITE};
use super::message_dto::AttachmentDto;
use super::messages::parse_uuid;
use super::new_account::{self, Act};
use super::storage_room::{Incoming, ensure_room, reserve_room};
use super::upload_errors::{body_cut, storage_error};
use crate::ids::{ChannelId, UserId};
use crate::media::{
    self, AppendError, Completing, MAX_OPEN_SESSIONS_PER_USER, Opened, UPLOAD_PART_MAX_BYTES,
    UPLOAD_SESSION_TTL, UploadMeta, Uploads,
};
use crate::permissions::Permissions;
use crate::store::{AttachmentSummary, now_ms};
use crate::video_sizes;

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
    /// Marks the finished file as a voice message, as `POST /attachments` takes it in its query.
    #[serde(flatten)]
    voice: VoiceFields,
}

#[derive(Serialize)]
struct UploadSessionDto {
    id: String,
    size: u64,
    /// Bytes received so far; the next part starts here.
    offset: u64,
    part_max_bytes: u64,
    expires_at: i64,
    /// Present, and true, on a session that completes into a voice message, so a client can tell
    /// a server that keeps the mark from one that ignored it.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    voice: bool,
}

impl UploadSessionDto {
    fn new(id: Uuid, meta: &UploadMeta, offset: u64) -> Self {
        Self {
            id: id.to_string(),
            size: meta.size,
            offset,
            part_max_bytes: UPLOAD_PART_MAX_BYTES,
            expires_at: meta.created_at + UPLOAD_SESSION_TTL.as_millis() as i64,
            voice: meta.voice.is_some(),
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
/// Then the modules' say.
pub(super) async fn may_attach(
    state: &AppState,
    user_id: UserId,
    channel: Option<&str>,
) -> Result<(), ApiError> {
    holds_attach(state, user_id, channel).await?;
    new_account::ask(state, user_id, Act::Attach).await?;
    let named = channel.and_then(|raw| uuid::Uuid::parse_str(raw).ok().map(ChannelId));
    super::module_hooks::check_permission(
        state,
        user_id,
        (super::module_hooks::Action::AttachmentUpload, named),
        holds_attach(state, user_id, channel),
    )
    .await?;
    Ok(())
}

/// The rights half of [`may_attach`].
async fn holds_attach(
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
    match allowed {
        true => Ok(()),
        false => Err(ApiError::Forbidden),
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
    let voice = req.voice.parse()?;
    if req.size == 0 {
        return Err(ApiError::BadRequest("attachment is empty"));
    }
    if req.size > super::trial_accounts::attachment_max_for(&state, ctx.user_id).await? {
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
    ensure_room(
        &state,
        Incoming::unwritten(i64::try_from(req.size).unwrap_or(i64::MAX)),
        None,
    )
    .await?;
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
        voice,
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
/// answers with the attachment the first one made, also when the first one
/// finished between this call's check of the session and its claim.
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
    if meta.size > super::trial_accounts::attachment_max_for(&state, ctx.user_id).await? {
        state.media.uploads().discard(id).await.map_err(io_error)?;
        return Err(ApiError::PayloadTooLarge);
    }
    if offset != meta.size {
        return Err(ApiError::Conflict("upload is not complete"));
    }
    let uploads = state.media.uploads();
    let completing = uploads
        .begin_completion(id)
        .await
        .map_err(|_| ApiError::Conflict("another part is still uploading"))?;
    let finishing = finish_claimed(state.clone(), ctx.user_id, (id, meta), completing);
    match super::panic_guard::spawn_request(finishing)
        .await
        .map_err(|_| ApiError::Internal)?
    {
        Ok(summary) => Ok((StatusCode::CREATED, Json(AttachmentDto::from(summary)))),
        // Gone since it was checked: a completion that finished meanwhile left its answer.
        Err(missing @ ApiError::NotFound(_)) => {
            replay_completed(&state, ctx.user_id, &upload_id, missing).await
        }
        Err(err) => Err(err),
    }
}

/// Stores a claimed session and remembers its answer. Run as its own task, because a proxy drops
/// a request that takes minutes and the caller's retry must find this work done, not cancelled.
async fn finish_claimed(
    state: AppState,
    user_id: UserId,
    (id, meta): (Uuid, UploadMeta),
    completing: Completing,
) -> Result<AttachmentSummary, ApiError> {
    let summary = store_completed(&state, user_id, (id, meta), &completing).await?;
    // Remembered before the claim goes, so a repeat never finds neither the session nor the answer.
    let completed = state.media.uploads().completed();
    completed.remember(id, user_id.0.to_string(), summary.id.clone());
    drop(completing);
    Ok(summary)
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
                .completed()
                .attachment(id, &user_id.0.to_string())
        })
        .and_then(|hex| media::from_hex(&hex));
    let Some(sha256) = found else {
        let completing =
            Uuid::parse_str(upload_id).is_ok_and(|id| state.media.uploads().is_busy(id));
        if completing {
            return Err(ApiError::Conflict("this upload is still being completed"));
        }
        return Err(missing);
    };
    match state.store.attachment_summary(&sha256).await? {
        Some(mut summary) => {
            summary.original = state.store.original_info_of(&sha256, user_id).await?;
            Ok((StatusCode::CREATED, Json(AttachmentDto::from(summary))))
        }
        None => Err(missing),
    }
}

async fn store_completed(
    state: &AppState,
    user_id: UserId,
    (id, meta): (Uuid, UploadMeta),
    completing: &Completing,
) -> Result<AttachmentSummary, ApiError> {
    let uploads = state.media.uploads();
    let finished = match completing.finish().await {
        Ok(Some(finished)) => finished,
        Ok(None) => {
            return Err(gone_or(uploads, id, ApiError::Conflict("upload is not complete")).await);
        }
        Err(AppendError::Io(err)) if err.kind() == io::ErrorKind::InvalidData => {
            return Err(discard_damaged(uploads, id, &err).await);
        }
        Err(AppendError::Io(err)) => return Err(session_error(uploads, id, err).await),
        Err(_) => return Err(ApiError::Internal),
    };
    let content_type = media::attachment_content_type(sniffable(&finished.sniff_prefix));
    if let Err(err) = must_be_audio(meta.voice.as_ref(), content_type) {
        uploads.discard(id).await.map_err(io_error)?;
        return Err(err);
    }
    let size = i64::try_from(finished.size).unwrap_or(i64::MAX);
    // A refusal leaves the session in place, so the client can complete it again once there is room.
    let mut reservation = reserve_room(state, Incoming::on_volume(size), Some(id)).await?;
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
    let prepared = match uploads.prepare(id, &finished.hex_id).await {
        Ok(prepared) => prepared,
        Err(err) => return Err(session_error(uploads, id, err).await),
    };
    let placing = state.media.blob_guard().await;
    if let Err(err) = uploads.place_prepared(prepared).await {
        return Err(session_error(uploads, id, err).await);
    }
    let sha256 =
        media::from_hex(&finished.hex_id).expect("a hex id from sha256 is well-formed hex");
    match &meta.voice {
        Some(voice) => {
            state
                .store
                .store_voice_attachment(&sha256, size, content_type, &meta.filename, user_id, voice)
                .await?
        }
        None => {
            state
                .store
                .store_attachment(&sha256, size, content_type, &meta.filename, Some(user_id))
                .await?
        }
    }
    drop(placing);
    drop(reservation);
    state.media.prewarm_preview(&finished.hex_id, content_type);
    let stored = state.store.smaller_file(&sha256).await?;
    let (size, content_type) = stored.unwrap_or_else(|| (size, content_type.to_owned()));
    let video = video_sizes::of_new(&state.store, &state.media, &sha256, &content_type).await;
    Ok(AttachmentSummary {
        id: finished.hex_id,
        filename: meta.filename,
        content_type,
        size,
        spoiler: false,
        voice: meta.voice,
        transcript: None,
        video,
        gif: None,
        original: None,
    })
}

/// `err`, unless session `id` is gone, which reads as missing.
async fn gone_or(uploads: &Uploads, id: Uuid, err: ApiError) -> ApiError {
    match uploads.status(id).await {
        Ok(None) => ApiError::NotFound("upload not found"),
        _ => err,
    }
}

/// A storage error on session `id`: one discarded meanwhile reads as missing, and logs as the
/// client's doing; anything else is [`io_error`].
async fn session_error(uploads: &Uploads, id: Uuid, err: std::io::Error) -> ApiError {
    if err.kind() == io::ErrorKind::NotFound && matches!(uploads.status(id).await, Ok(None)) {
        tracing::info!(upload = %id, "an upload session was discarded while it was completed");
        return ApiError::NotFound("upload not found");
    }
    io_error(err)
}

/// Drops a session whose stored bytes are damaged, which no retry can complete, so it stops
/// holding the member's open-session cap; the client sends the file again.
async fn discard_damaged(uploads: &Uploads, id: Uuid, err: &std::io::Error) -> ApiError {
    tracing::error!(upload = %id, error = %err, "an upload session's stored bytes are damaged; discarded it");
    if let Err(err) = uploads.discard(id).await {
        return io_error(err);
    }
    ApiError::NotFound("the upload was damaged on the server; send it again")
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

fn io_error(err: io::Error) -> ApiError {
    storage_error(err, "upload session storage failed")
}
