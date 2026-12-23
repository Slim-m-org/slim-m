// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ending a poll early, which is up to whoever made it.

use axum::extract::{Path, State};
use axum::http::StatusCode;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::WRITE;
use super::super::messages::{NOT_AUTHOR_CODE, parse_uuid};
use super::super::participant::Participant;
use super::super::viewable_message::viewable_message;
use crate::ids::MessageId;
use crate::store::PollEnd;
use crate::sweeps::tell_poll_end;

pub(super) async fn end(
    Participant(ctx): Participant<WRITE>,
    Path(message_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let message_id = MessageId(parse_uuid(&message_id)?);
    let (message, _) = viewable_message(&state, ctx.user_id, message_id).await?;
    if message.author_id != Some(ctx.user_id) {
        return Err(ApiError::Coded {
            status: StatusCode::FORBIDDEN,
            message: "only the author can end a poll",
            code: NOT_AUTHOR_CODE,
        });
    }
    match state.store.end_poll(message_id).await? {
        PollEnd::NoPoll => return Err(ApiError::NotFound("no such poll")),
        PollEnd::WasOver => {}
        PollEnd::Ended(poll) => tell_poll_end(&state.hub, poll),
    }
    Ok(StatusCode::NO_CONTENT)
}
