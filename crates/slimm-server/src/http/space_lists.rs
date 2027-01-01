// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `/me/space-list`: the caller's own list of Spaces, sealed by their app (decision 0174).
//!
//! Meant for the official Space and off everywhere else (`SLIMM_SPACE_LIST`): the app asks no
//! other for it. Only the owner reaches it, nothing here can open it, and nothing about it is
//! logged or shown to an admin.
//!
//! Starting one takes the password, because the app makes the key from what was typed: a mistake
//! would seal the list with a password nobody knows. Reading it back takes the password too, or
//! the proof that the device already holds the key, since a session alone must not be enough to
//! carry the bytes away.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::http::StatusCode;
use axum::routing::{get, post};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE, require_human};
use super::reauth::require_password;
use crate::hub::Event;
use crate::store::{MAX_SPACE_LIST_BYTES, NewSpaceList, SessionContext};

/// The largest list as base64, and room for the rest of the body.
const BODY_LIMIT: usize = MAX_SPACE_LIST_BYTES / 3 * 4 + 8 * 1024;

/// What [`PutSpaceListRequest::proof`] decodes to.
const PROOF_BYTES: usize = 32;

pub fn routes(state: &AppState) -> Router<AppState> {
    match state.space_lists {
        true => Router::new()
            .route("/me/space-list", get(revision).put(write).delete(forget))
            .route("/me/space-list/open", post(open))
            .layer(DefaultBodyLimit::max(BODY_LIMIT)),
        false => Router::new(),
    }
}

/// `null` while the caller keeps no list here.
#[derive(Serialize)]
struct SpaceListStateDto {
    revision: Option<i64>,
}

#[derive(Deserialize)]
struct OpenSpaceListRequest {
    #[serde(default)]
    password: Option<String>,
    #[serde(default)]
    proof: Option<String>,
}

#[derive(Serialize)]
struct SpaceListDto {
    /// Base64; `null` while the caller keeps no list here.
    sealed: Option<String>,
    revision: Option<i64>,
}

#[derive(Deserialize)]
struct PutSpaceListRequest {
    sealed: String,
    /// What reads this list back later without the password, made from the key it is sealed with.
    proof: String,
    /// The revision this was made from; absent to start a list.
    #[serde(default)]
    replaces: Option<i64>,
    /// Needed to start a list, and checked whenever it is there, as when one that no longer opens
    /// is started over.
    #[serde(default)]
    password: Option<String>,
}

#[derive(Serialize)]
struct SpaceListRevisionDto {
    revision: i64,
}

async fn revision(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<SpaceListStateDto>, ApiError> {
    let list = state.store.space_list(ctx.user_id).await?;
    Ok(Json(SpaceListStateDto {
        revision: list.map(|l| l.revision),
    }))
}

async fn open(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(req): Json<OpenSpaceListRequest>,
) -> Result<Json<SpaceListDto>, ApiError> {
    let Some(list) = state.store.space_list(ctx.user_id).await? else {
        return Ok(Json(SpaceListDto {
            sealed: None,
            revision: None,
        }));
    };
    match req.proof.as_deref() {
        Some(proof) if proof_hash(proof)? == list.proof_hash => {}
        Some(_) => {
            return Err(ApiError::ForbiddenBecause(
                "the list was locked with another password",
            ));
        }
        None => require_password(&state, ctx.user_id, req.password.as_deref()).await?,
    }
    Ok(Json(SpaceListDto {
        sealed: Some(BASE64.encode(list.sealed)),
        revision: Some(list.revision),
    }))
}

/// Only the hash is kept, so a copy of the database does not read lists back over the network.
fn proof_hash(proof: &str) -> Result<Vec<u8>, ApiError> {
    let proof = BASE64
        .decode(proof)
        .ok()
        .filter(|proof| proof.len() == PROOF_BYTES)
        .ok_or(ApiError::BadRequest("the proof must be 32 bytes as base64"))?;
    Ok(Sha256::digest(proof).to_vec())
}

async fn write(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(req): Json<PutSpaceListRequest>,
) -> Result<Json<SpaceListRevisionDto>, ApiError> {
    require_human(&state, ctx.user_id).await?;
    let sealed = BASE64
        .decode(&req.sealed)
        .map_err(|_| ApiError::BadRequest("the list must be base64"))?;
    if sealed.is_empty() || sealed.len() > MAX_SPACE_LIST_BYTES {
        return Err(ApiError::BadRequest("the list has an unusable size"));
    }
    let proof_hash = proof_hash(&req.proof)?;
    if req.replaces.is_none() || req.password.is_some() {
        require_password(&state, ctx.user_id, req.password.as_deref()).await?;
    }
    let list = NewSpaceList {
        sealed: &sealed,
        proof_hash: &proof_hash,
    };
    let revision = state
        .store
        .put_space_list(ctx.user_id, list, req.replaces)
        .await?
        .ok_or(ApiError::Conflict("another device changed the list"))?;
    announce(&state, &ctx);
    Ok(Json(SpaceListRevisionDto { revision }))
}

/// Switching it off is never refused, and is repeatable.
async fn forget(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    if state.store.delete_space_list(ctx.user_id).await? {
        announce(&state, &ctx);
    }
    Ok(StatusCode::NO_CONTENT)
}

fn announce(state: &AppState, ctx: &SessionContext) {
    state.hub.publish(Event::SpaceListChanged {
        user_id: ctx.user_id,
        device_id: ctx.device_id,
    });
}
