// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ending a poll early, which is up to whoever made it or may manage messages.

use axum::extract::{Path, State};
use axum::http::StatusCode;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::WRITE;
use super::super::messages::{NOT_AUTHOR_CODE, parse_uuid};
use super::super::participant::Participant;
use super::super::post_commit::after_commit;
use super::super::viewable_message::viewable_message;
use crate::ids::{MessageId, UserId};
use crate::permissions::Permissions;
use crate::store::{Message, PollEnd};
use crate::sweeps::tell_poll_end;

pub(super) async fn end(
    Participant(ctx): Participant<WRITE>,
    Path(message_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let message_id = MessageId(parse_uuid(&message_id)?);
    let (message, permissions) = viewable_message(&state, ctx.user_id, message_id).await?;
    let is_author = message.author_id == Some(ctx.user_id);
    if !is_author && !permissions.contains(Permissions::MANAGE_MESSAGES) {
        return Err(ApiError::Coded {
            status: StatusCode::FORBIDDEN,
            message: "only the author or a moderator can end a poll",
            code: NOT_AUTHOR_CODE,
        });
    }
    match state.store.end_poll(message_id).await? {
        PollEnd::NoPoll => return Err(ApiError::NotFound("no such poll")),
        PollEnd::WasOver => {}
        PollEnd::Ended(poll) => {
            tell_poll_end(&state.hub, poll);
            if !is_author {
                after_commit("its audit row", record(&state, ctx.user_id, &message).await);
            }
        }
    }
    Ok(StatusCode::NO_CONTENT)
}

/// Somebody closing another's poll is a moderation act, so the audit log says who did.
async fn record(state: &AppState, actor: UserId, message: &Message) -> anyhow::Result<()> {
    let detail = serde_json::json!({
        "channel_id": message.channel_id.to_string(),
        "author_id": message.author_id.map(|id| id.to_string()),
    });
    let target = message.id.to_string();
    state
        .store
        .record_admin_change(actor, "poll.close", Some(&target), &detail.to_string())
        .await
}
