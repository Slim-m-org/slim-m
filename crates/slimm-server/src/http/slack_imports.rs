// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copying a Slack workspace in from its export file, for the owner of the Space. Once the file
//! was read, the routes of `discord_imports` show, start, pause and cancel the copy.

use axum::Router;
use axum::body::Body;
use axum::extract::State;
use axum::http::StatusCode;
use axum::routing::{post, put};
use serde::Deserialize;

use super::AppState;
use super::discord_imports::{ImportDto, for_owner};
use super::error::ApiError;
use super::extract::{AuthedLimited, Json, Query, WRITE};
use super::upload_errors::body_cut;
use crate::discord::import::NoPart;
use crate::media::sanitize_display_filename;

pub fn routes(state: &AppState) -> Router<AppState> {
    match state.discord_imports.slack().is_on {
        true => Router::new().route("/slack-import", post(begin)),
        false => Router::new(),
    }
}

/// Mounted beside `POST /attachments`, outside the total-time request timeout.
pub fn part_routes(state: &AppState) -> Router<AppState> {
    match state.discord_imports.slack().is_on {
        true => Router::new().route("/slack-import/file", put(receive)),
        false => Router::new(),
    }
}

impl From<NoPart> for ApiError {
    fn from(why: NoPart) -> Self {
        match why {
            NoPart::Refused(why) => why.into(),
            NoPart::Cut => body_cut(),
            NoPart::TooLarge => Self::PayloadTooLarge,
            NoPart::NoRoom => Self::InsufficientStorage,
        }
    }
}

#[derive(Deserialize)]
struct BeginBody {
    file_name: String,
    size: u64,
}

async fn begin(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    State(state): State<AppState>,
    Json(body): Json<BeginBody>,
) -> Result<(StatusCode, Json<ImportDto>), ApiError> {
    let imports = for_owner(&state, &ctx).await?;
    if body.size == 0 {
        return Err(ApiError::BadRequest("the file is empty"));
    }
    let name = sanitize_display_filename(&body.file_name);
    let status = imports
        .begin_slack(&state, ctx.user_id, (&name, body.size))
        .await?;
    Ok((StatusCode::CREATED, Json(status.into())))
}

#[derive(Deserialize)]
struct PartParams {
    offset: u64,
}

/// A part that does not begin where the file ends is a 409, so the client asks again how much is
/// here and no byte is written twice.
async fn receive(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Query(params): Query<PartParams>,
    State(state): State<AppState>,
    body: Body,
) -> Result<Json<ImportDto>, ApiError> {
    let imports = for_owner(&state, &ctx).await?;
    let part = body.into_data_stream();
    let status = imports.receive(&state, params.offset, part).await?;
    Ok(Json(status.into()))
}
