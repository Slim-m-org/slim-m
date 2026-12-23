// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Starting a private thread: see `crate::store::private_threads` for who sees one.

use std::sync::Arc;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::routing::post;
use serde::Deserialize;

use super::AppState;
use super::channels::channel_dto::ChannelDto;
use super::channels::channel_slow_mode::validate_slow_mode_seconds;
use super::channels::channel_validation::validate_channel_name;
use super::error::ApiError;
use super::extract::{Json, WRITE};
use super::messages::parse_uuid;
use super::participant::Participant;
use crate::hub::Event;
use crate::ids::ChannelId;
use crate::permissions::Permissions;
use crate::store::{NewPrivateThread, PrivateThreadError};

const BODY_LIMIT: usize = 4 * 1024;

/// What starting one takes in the channel it is for. Stricter than the thread itself calls for,
/// until its review: docs/discord-compat/design.md, "Private threads".
const NEEDED: Permissions = Permissions::VIEW_CHANNEL
    .union(Permissions::SEND_MESSAGES)
    .union(Permissions::MANAGE_CHANNELS)
    .union(Permissions::MANAGE_ROLES);

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/private-threads", post(start))
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct StartRequest {
    /// A UUIDv7 of the caller's, so asking again makes no second one.
    id: String,
    name: String,
    #[serde(default)]
    slow_mode_seconds: i64,
    #[serde(default = "yes")]
    invitable: bool,
}

fn yes() -> bool {
    true
}

/// The caller is its first member and brings in the others, who have to see the channel too.
async fn start(
    Participant(ctx): Participant<WRITE>,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<StartRequest>,
) -> Result<Json<ChannelDto>, ApiError> {
    let under = ChannelId(parse_uuid(&channel_id)?);
    let held = state
        .store
        .permissions_in_channel(ctx.user_id, under)
        .await?;
    if !held.contains(NEEDED) {
        return Err(ApiError::Forbidden);
    }
    let new = NewPrivateThread {
        id: ChannelId(parse_uuid(&req.id)?),
        under,
        name: validate_channel_name(&req.name)?,
        slow_mode_seconds: validate_slow_mode_seconds(req.slow_mode_seconds)?,
        by: ctx.user_id,
        invitable: req.invitable,
    };
    let made = match state.store.start_private_thread(new).await {
        Ok(made) => made,
        Err(PrivateThreadError::NoPlace) => {
            return Err(ApiError::BadRequest(
                "a private thread belongs to a text channel, not to a thread",
            ));
        }
        Err(PrivateThreadError::TooMany) => {
            return Err(ApiError::Conflict("the channel has too many threads"));
        }
        Err(PrivateThreadError::Channel(err)) => return Err(err.into()),
    };
    if made.fresh {
        let channel = Arc::new(made.channel.clone());
        state.hub.publish(Event::ChannelCreated(channel, true));
    }
    Ok(Json(ChannelDto::with_restricted(made.channel, true)))
}
