// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where a message of the copied Discord server is here, by Discord's number of it, so that a
//! link to it can open the copy.

use axum::Router;
use axum::extract::{Path, State};
use axum::routing::get;
use serde::Serialize;
use slimm_discord::ids::{Kind, Snowflake};

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json};
use super::viewable_message::{NO_SUCH_MESSAGE, viewable_message};
use crate::ids::MessageId;

pub fn routes() -> Router<AppState> {
    Router::new().route("/copied-messages/{number}", get(find))
}

#[derive(Serialize)]
struct CopiedPlace {
    channel_id: String,
    message_id: String,
    /// For a message in a thread, the channel the thread is in.
    #[serde(skip_serializing_if = "Option::is_none")]
    thread_parent_channel_id: Option<String>,
}

/// One 404 for a number that is none, a message that was not copied, one that is gone and one the
/// caller may not see, so nothing can be learned about what is hidden.
async fn find(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(number): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<CopiedPlace>, ApiError> {
    let number = Snowflake::parse(&number).ok_or(ApiError::NotFound(NO_SUCH_MESSAGE))?;
    let key = state.store.discord_key().await?;
    let id = MessageId(number.imported_uuid(Kind::Message, &key));
    let (message, _) = viewable_message(&state, ctx.user_id, id).await?;
    let channel = state.store.channel(message.channel_id).await?;
    let thread_of = match channel.and_then(|channel| channel.parent_message_id) {
        Some(parent) => state.store.message_including_deleted(parent).await?,
        None => None,
    };
    Ok(Json(CopiedPlace {
        channel_id: message.channel_id.to_string(),
        message_id: message.id.to_string(),
        thread_parent_channel_id: thread_of.map(|parent| parent.channel_id.to_string()),
    }))
}
