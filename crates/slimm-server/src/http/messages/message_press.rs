// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's message as the answer to a press or command, whichever route it is sent through.

use slimm_discord::command::{MESSAGE, USER};

use super::super::AppState;
use super::super::error::ApiError;
use super::super::interactions::{answer, own_interaction};
use super::super::post_commit::after_commit;
use super::parse_uuid;
use crate::ids::{ChannelId, InteractionId, MessageId, UserId};
use crate::store::{Interaction, InteractionKind, Message};

/// The press or command this message answers, which must be the sender's own.
pub(in crate::http) async fn answered(
    state: &AppState,
    (bot, channel): (UserId, ChannelId),
    named: Option<&str>,
) -> Result<Option<Interaction>, ApiError> {
    let Some(raw) = named else {
        return Ok(None);
    };
    let press = InteractionId(parse_uuid(raw)?);
    Ok(Some(own_interaction(state, bot, channel, press).await?))
}

/// Stores for a command who ran it, to be read above its answer. Before the live frame, which reads it.
pub(in crate::http) async fn name_cause(state: &AppState, sent: &Message, press: &Interaction) {
    // A message from before the press does not answer it, whatever a retry says.
    if press.kind == InteractionKind::Command && sent.created_at >= press.created_at {
        after_commit("its command", store_cause(state, sent.id, press).await);
    }
}

/// Ends the wait of the person's control. Sent is sent, so a failure is only logged.
pub(in crate::http) async fn settle(state: &AppState, press: &Interaction) {
    if answer(state, press).await.is_err() {
        tracing::warn!("a press was answered but not marked so");
    }
}

/// Remembers which command message `id` answers, and who ran it, unless the bot told that
/// person in private first: then nobody else is to learn of it.
async fn store_cause(state: &AppState, id: MessageId, command: &Interaction) -> anyhow::Result<()> {
    if answered_privately(state, command).await? {
        return Ok(());
    }
    let kind = match command.command_kind {
        Some(USER) => "user",
        Some(MESSAGE) => "message",
        _ => "chat",
    };
    let named = (command.custom_id.as_str(), kind);
    let person = command.clicker_id;
    state.store.set_command_cause(id, person, named).await
}

async fn answered_privately(state: &AppState, command: &Interaction) -> anyhow::Result<bool> {
    let answer = state.store.discord_answer(command.id).await?;
    if answer.is_some_and(|answer| answer.ephemeral) {
        return Ok(true);
    }
    let held = state.hub.private_messages();
    let anchor = MessageId(command.id.0);
    let mut told = held.of(command.bot_id).into_iter();
    Ok(told.any(|id| {
        held.get(id)
            .is_some_and(|held| held.message.in_reply_to_id == anchor)
    }))
}
