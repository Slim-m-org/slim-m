// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message whose text is a command: its bot gets it, and nobody ever sees the text.

use axum::http::StatusCode;

use super::super::AppState;
use super::super::app_commands;
use super::super::error::ApiError;
use super::MessageDto;
use crate::hub::Event;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::Interaction;

/// Hands `content` to its bot when it spells a command, once however often it is sent.
/// `None` means that it is an ordinary message after all.
pub(super) async fn run(
    state: &AppState,
    place: (UserId, ChannelId, MessageId),
    content: &str,
    slow_mode_window_ms: Option<i64>,
    rich_forms: bool,
) -> Result<Option<MessageDto>, ApiError> {
    let (author_id, channel_id, message_id) = place;
    let command = app_commands::typed(state, author_id, channel_id, content).await;
    let store = &state.store;
    let Some(command) = command.map_err(ApiError::about_a_command)? else {
        return match store.command_is_waiting(message_id).await? {
            true => Err(command_gone()),
            false => Ok(None),
        };
    };
    let display_name = app_commands::name_of(state, author_id).await?;
    let interaction = Interaction {
        rich_forms,
        ..command.interaction(place)
    };
    let mut sent = store
        .send_command(message_id, &interaction, slow_mode_window_ms)
        .await?;
    if let Some(stored) = store.take_command(&interaction).await? {
        command.publish(state, stored, display_name);
        state.hub.publish(Event::CommandTaken {
            author_id,
            channel_id,
            message_id,
        });
    } else if store.command_is_waiting(message_id).await? {
        return Err(command_gone());
    }
    // A client that knows nothing of commands shows this until it hears that it is gone.
    content.clone_into(&mut sent.message.content);
    Ok(Some(MessageDto::deleted(sent.message)))
}

/// A command that was stored and never handed over, and that its bot took back since.
fn command_gone() -> ApiError {
    ApiError::CommandRefused {
        status: StatusCode::CONFLICT,
        message: "That command no longer exists, so it was not run.".to_owned(),
    }
}
