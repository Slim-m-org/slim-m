// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where the data key lives, and the one confirmation that it was exported out of band.
//! The key itself never crosses the API: `slimm-server export-data-key` prints it on the host.

use axum::Router;
use axum::extract::{DefaultBodyLimit, State};
use axum::middleware::from_fn;
use axum::routing::{get, post};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE, require_manage_server};
use super::post_commit::run_to_completion;
use crate::admin_alerts::{AlertKind, Notifier};
use crate::blob_sealing;
use crate::store::DataKeyStatus;

const BODY_LIMIT: usize = 1024;

/// The data key routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/space/data-key", get(status))
        .route(
            "/space/data-key/confirm",
            // Dropped midway, the seal would leave a pool connection with a shortened busy timeout.
            post(confirm).layer(from_fn(run_to_completion)),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct DataKeyStatusDto {
    source: &'static str,
    recoverable: bool,
    confirmed: bool,
    identity_sealed: bool,
    stale_file: bool,
    /// `off`, `waiting_for_recoverable_key` or `on`.
    blob_sealing: &'static str,
}

impl DataKeyStatusDto {
    fn of(status: DataKeyStatus, state: &AppState) -> Self {
        Self {
            source: status.source,
            recoverable: status.recoverable,
            confirmed: status.confirmed,
            identity_sealed: status.identity_sealed,
            stale_file: status.stale_file,
            blob_sealing: blob_sealing::current(state.media.sealing()).as_str(),
        }
    }
}

#[derive(Deserialize)]
struct ConfirmRequest {
    checksum: String,
}

async fn status(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<DataKeyStatusDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    let status = state.store.data_key_status().await?;
    Ok(Json(DataKeyStatusDto::of(status, &state)))
}

async fn confirm(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(req): Json<ConfirmRequest>,
) -> Result<Json<DataKeyStatusDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    if !state.store.confirm_data_key_export(&req.checksum).await? {
        return Err(ApiError::BadRequest(
            "that is not the checksum of this server's data key",
        ));
    }
    state.store.seal_identity_seed_if_recoverable().await?;
    let sealing = state.media.sealing();
    blob_sealing::apply(&state.store, sealing, sealing.wanted()).await?;
    Notifier::from_state(&state)
        .resolve(AlertKind::DataKey, "volume")
        .await;
    let status = state.store.data_key_status().await?;
    Ok(Json(DataKeyStatusDto::of(status, &state)))
}
