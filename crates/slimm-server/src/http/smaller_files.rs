// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making the files that are stored here smaller, asked for by hand (decision 0180). Checking
//! changes nothing and needs MANAGE_SERVER; taking the originals away needs ADMINISTRATOR.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{
    AUTHED_READ, AuthedLimited, Json, WRITE, require_base_permission, require_manage_server,
};
use crate::permissions::Permissions;
use crate::smaller::{self, Found, WaitingFor};
use crate::store::smaller::{PICTURE_STEP, PassState, Scope, VIDEO_STEP};

const BODY_LIMIT: usize = 1024;
const AT_WORK: &str = "an analysis or a compression is running already";

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/space/storage/smaller", get(show))
        .route("/space/storage/smaller/check", post(check))
        .route("/space/storage/smaller/start", post(start))
        .route("/space/storage/smaller/pause", post(pause))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct SmallerFilesDto {
    /// checking, checked, running, paused or done; absent before the first check and after one
    /// that was stopped.
    state: Option<PassState>,
    /// Which check or pass this is, for the start to name.
    turn: i64,
    /// Which files it is about: all, or copied.
    scope: Scope,
    /// Files are here that nobody uploaded, so `copied` is a choice.
    has_copied_files: bool,
    /// Videos can be made smaller here too.
    has_video_transcoder: bool,
    /// What the pass is about, pictures before videos.
    pictures: bool,
    videos: bool,
    found: Option<Found>,
    /// Files to look at, or to try while checking.
    total: i64,
    looked: i64,
    /// Files that got smaller or lost the original kept beside them.
    made: i64,
    saved_bytes: i64,
    /// Why a running pass does nothing right now: copy, export, read_only, disk or
    /// transcoder.
    waiting_for: Option<WaitingFor>,
}

async fn about(state: &AppState) -> Result<Json<SmallerFilesDto>, ApiError> {
    let has_copied_files = state.store.has_copied_server().await?;
    let has_video_transcoder = state.video_transcoder.is_set();
    let Some(pass) = state.store.smaller_pass().await? else {
        return Ok(Json(SmallerFilesDto {
            state: None,
            turn: 0,
            scope: Scope::All,
            has_copied_files,
            has_video_transcoder,
            pictures: false,
            videos: false,
            found: None,
            total: 0,
            looked: 0,
            made: 0,
            saved_bytes: 0,
            waiting_for: None,
        }));
    };
    let waiting_for = match pass.state {
        PassState::Running => smaller::waiting_for(state, 0, pass.step).await?,
        _ => None,
    };
    let found = pass.found.as_deref();
    Ok(Json(SmallerFilesDto {
        state: Some(pass.state).filter(|it| *it != PassState::Stopped),
        turn: pass.turn,
        scope: pass.scope,
        has_copied_files,
        has_video_transcoder,
        pictures: pass.kinds & PICTURE_STEP > 0,
        videos: pass.kinds & VIDEO_STEP > 0,
        found: found.and_then(|found| serde_json::from_str(found).ok()),
        total: pass.total,
        looked: pass.looked,
        made: pass.made,
        saved_bytes: pass.bytes_before - pass.bytes_after,
        waiting_for,
    }))
}

async fn show(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<SmallerFilesDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    about(&state).await
}

#[derive(Deserialize)]
struct CheckBody {
    scope: Scope,
}

async fn check(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(body): Json<CheckBody>,
) -> Result<(StatusCode, Json<SmallerFilesDto>), ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    let turn = state.store.begin_smaller_check(body.scope).await?;
    let turn = turn.ok_or(ApiError::Conflict(AT_WORK))?;
    state.store.forget_smaller_tries().await?;
    smaller::go_on(&state, turn);
    Ok((StatusCode::ACCEPTED, about(&state).await?))
}

#[derive(Deserialize)]
struct StartBody {
    turn: i64,
    /// Both only count for a new pass. An app that does not know them means pictures.
    #[serde(default = "yes")]
    pictures: bool,
    #[serde(default)]
    videos: bool,
}

fn yes() -> bool {
    true
}

/// Begins with what was checked, or goes on after a pause. Somebody else may have checked other
/// files since the caller looked, so the caller says which check they saw.
async fn start(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(body): Json<StartBody>,
) -> Result<(StatusCode, Json<SmallerFilesDto>), ApiError> {
    require_base_permission(&state, ctx.user_id, Permissions::ADMINISTRATOR).await?;
    if body.videos && !state.video_transcoder.is_set() {
        return Err(ApiError::Conflict("videos require the video transcoder"));
    }
    let kinds = i64::from(body.pictures) * PICTURE_STEP + i64::from(body.videos) * VIDEO_STEP;
    if kinds == 0 {
        return Err(ApiError::BadRequest("choose images, videos or both"));
    }
    let turn = state.store.begin_smaller_pass(body.turn, kinds).await?;
    let turn = turn.ok_or(ApiError::Conflict("analyze the stored files first"))?;
    smaller::go_on(&state, turn);
    Ok((StatusCode::ACCEPTED, about(&state).await?))
}

/// Pauses a pass, or ends a check. The file it is at may still be finished, and nothing that was
/// made smaller comes back.
async fn pause(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<Json<SmallerFilesDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    if !state.store.pause_smaller_pass().await? {
        return Err(ApiError::Conflict("no analysis or compression is running"));
    }
    about(&state).await
}
