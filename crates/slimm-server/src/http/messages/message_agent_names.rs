// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The name a bot gives one of its messages, for a program that speaks for several agents.
//! Kept where a webhook post's own name is; see the addendum of 2026-12-27 to decision 0030.

use super::super::AppState;
use super::super::error::ApiError;
use super::super::webhooks::shown_name;
use crate::ids::{MessageId, UserId};
use crate::look_alike::look;

/// The name to show on message `id`, by the rules of a webhook post's and never one that passes
/// for somebody here. Unlike a webhook's it is refused, as nobody has to keep an old sender alive.
///
/// A retry keeps the name that was stored. It is never refused for somebody's name, as the message
/// is there already, but gives it no such name either.
pub(super) async fn honored(
    state: &AppState,
    bot: UserId,
    id: MessageId,
    asked: Option<&str>,
) -> Result<Option<String>, ApiError> {
    if asked.is_none() {
        return Ok(None);
    }
    if !state.store.is_bot(bot).await? {
        return Err(ApiError::BadRequest("agent_name is for bot accounts only"));
    }
    if let Some(stored) = state.store.webhook_message_username(id).await? {
        return Ok(Some(stored));
    }
    let Some(name) = shown_name("agent_name", asked)? else {
        return Ok(None);
    };
    if !is_somebodys(state, bot, &name).await? {
        return Ok(Some(name));
    }
    match state.store.message_including_deleted(id).await? {
        Some(_) => Ok(None),
        None => Err(ApiError::BadRequest(
            "agent_name looks like the name of somebody here",
        )),
    }
}

/// Off the async workers: a large community takes tens of milliseconds to compare.
async fn is_somebodys(state: &AppState, bot: UserId, name: &str) -> anyhow::Result<bool> {
    let others = state.store.names_of_others(bot).await?;
    let wanted = look(name);
    let compared =
        tokio::task::spawn_blocking(move || others.iter().any(|other| look(other) == wanted));
    Ok(compared.await?)
}
