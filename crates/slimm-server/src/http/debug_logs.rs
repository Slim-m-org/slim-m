// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Debug logs members send to the admins: any member submits one, holders of
//! `MANAGE_SERVER` or `READ_DEBUG_LOGS` list and read them, and only `MANAGE_SERVER` deletes.
//!
//! Submitting charges `Class::Upload`: a log is up to [`MAX_LOG_BYTES`] of disk per request.

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::get;
use serde::{Deserialize, Serialize};

use super::AppState;
use super::device_client_info::validate_client_info;
use super::error::ApiError;
use super::extract::{
    Authed, AuthedLimited, Json, Query, UPLOAD, enforce, require_base_permission,
    require_manage_server,
};
use super::hidden_chars::is_hidden_in_prose;
use super::participant::require_admitted;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{DebugLogFull, DebugLogSummary, NewDebugLog};

/// The log text a submission may carry.
const MAX_LOG_BYTES: usize = 1024 * 1024;
/// Room for JSON escaping around [`MAX_LOG_BYTES`], so the cap is the clear error and not a bare 413.
const BODY_LIMIT: usize = MAX_LOG_BYTES * 2 + 4096;
const MAX_NOTE_CHARS: usize = 500;
const MAX_LABEL_CHARS: usize = 64;
const PAGE_DEFAULT: i64 = 50;
const PAGE_MAX: i64 = 200;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/debug-logs", get(list).post(submit))
        .route("/debug-logs/{id}", get(read).delete(remove))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct SubmitRequest {
    log: String,
    #[serde(default)]
    note: String,
    app_version: String,
    platform: String,
}

#[derive(Serialize)]
struct SubmittedDto {
    id: i64,
    created_at: i64,
}

#[derive(Serialize)]
struct DebugLogDto {
    id: i64,
    user_id: String,
    username: String,
    display_name: String,
    note: String,
    app_version: String,
    platform: String,
    size_bytes: i64,
    created_at: i64,
}

#[derive(Serialize)]
struct DebugLogTextDto {
    #[serde(flatten)]
    summary: DebugLogDto,
    log: String,
}

impl From<DebugLogSummary> for DebugLogDto {
    fn from(row: DebugLogSummary) -> Self {
        Self {
            id: row.id,
            user_id: row.user_id.to_string(),
            username: row.username,
            display_name: row.display_name,
            note: row.note,
            app_version: row.app_version,
            platform: row.platform,
            size_bytes: row.size_bytes,
            created_at: row.created_at,
        }
    }
}

impl From<DebugLogFull> for DebugLogTextDto {
    fn from(row: DebugLogFull) -> Self {
        Self {
            summary: row.summary.into(),
            log: row.log,
        }
    }
}

#[derive(Deserialize)]
struct ListQuery {
    before: Option<i64>,
    limit: Option<i64>,
}

fn label(value: &str, what: &'static str) -> Result<String, ApiError> {
    validate_client_info(value, MAX_LABEL_CHARS)?.ok_or(ApiError::BadRequest(what))
}

async fn submit(
    AuthedLimited(ctx): AuthedLimited<UPLOAD>,
    State(state): State<AppState>,
    Json(req): Json<SubmitRequest>,
) -> Result<(StatusCode, Json<SubmittedDto>), ApiError> {
    // Only the gate: a timed-out member still reports a bug to the admins, who alone read it.
    require_admitted(&state, ctx.user_id).await?;
    if req.log.trim().is_empty() {
        return Err(ApiError::BadRequest("the debug log is empty"));
    }
    if req.log.len() > MAX_LOG_BYTES {
        return Err(ApiError::BadRequest("the debug log is over 1 MiB"));
    }
    let note = req.note.trim();
    if note.chars().count() > MAX_NOTE_CHARS {
        return Err(ApiError::BadRequest("the note is over 500 characters"));
    }
    if note.chars().any(is_hidden_in_prose) {
        return Err(ApiError::BadRequest(
            "the note must not contain control or invisible characters",
        ));
    }
    let app_version = label(&req.app_version, "app_version must be 1 to 64 characters")?;
    let platform = label(&req.platform, "platform must be 1 to 64 characters")?;
    let new = NewDebugLog {
        note,
        app_version: &app_version,
        platform: &platform,
        log: &req.log,
    };
    let (id, created_at) = state.store.submit_debug_log(ctx.user_id, &new).await?;
    Ok((StatusCode::CREATED, Json(SubmittedDto { id, created_at })))
}

fn parse_id(raw: &str) -> Result<i64, ApiError> {
    raw.parse()
        .map_err(|_| ApiError::BadRequest("the debug log id must be a number"))
}

/// Either bit reads; `READ_DEBUG_LOGS` alone is what a bug triage account is given.
async fn require_reader(state: &AppState, user_id: UserId) -> Result<(), ApiError> {
    let held = state.store.base_permissions(user_id).await?;
    let bit = if held.contains(Permissions::MANAGE_SERVER) {
        Permissions::MANAGE_SERVER
    } else {
        Permissions::READ_DEBUG_LOGS
    };
    require_base_permission(state, user_id, bit).await?;
    Ok(())
}

async fn list(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
    Query(query): Query<ListQuery>,
) -> Result<Json<Vec<DebugLogDto>>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_reader(&state, ctx.user_id).await?;
    let limit = query.limit.unwrap_or(PAGE_DEFAULT).clamp(1, PAGE_MAX);
    let rows = state.store.list_debug_logs(query.before, limit).await?;
    Ok(Json(rows.into_iter().map(Into::into).collect()))
}

async fn read(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> Result<Json<DebugLogTextDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    require_reader(&state, ctx.user_id).await?;
    let id = parse_id(&id)?;
    let row = state
        .store
        .debug_log(id)
        .await?
        .ok_or(ApiError::NotFound("debug log not found"))?;
    Ok(Json(row.into()))
}

async fn remove(
    Authed(ctx): Authed,
    parts: Parts,
    State(state): State<AppState>,
    Path(id): Path<String>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_server(&state, ctx.user_id).await?;
    let id = parse_id(&id)?;
    state.store.delete_debug_log(id).await?;
    Ok(StatusCode::NO_CONTENT)
}
