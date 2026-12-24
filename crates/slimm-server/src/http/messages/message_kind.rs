// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which messages an edit may rewrite: only one whose text is the message.

use super::super::AppState;
use super::super::embeds;
use super::super::error::ApiError;
use super::message_files::NewFiles;
use crate::ids::{MessageId, UserId};

/// Refuses an edit of a call record, a poll or an app launch: their text is not what they are,
/// and rewritten words would stand on a card the client draws for something else.
pub(super) async fn refuse_card_edit(
    state: &AppState,
    id: MessageId,
    author: UserId,
) -> Result<(), ApiError> {
    let ids = [id];
    let (calls, polls, apps) = tokio::try_join!(
        state.store.calls_for_messages(&ids),
        state.store.polls_for_messages(&ids, author),
        state.store.app_surfaces_for_messages(&ids),
    )?;
    if calls.is_empty() && polls.is_empty() && apps.is_empty() {
        return Ok(());
    }
    Err(ApiError::BadRequest(
        "only a text message can be edited, not a call, poll or app",
    ))
}

/// Whether a bot's message shows something once its text is cleared: a file, a control, or an
/// embed. A person's message never does, since their client offers deleting it instead.
pub(super) async fn stands_without_text(
    state: &AppState,
    author: UserId,
    message_id: MessageId,
    new_embeds: Option<&[crate::store::NewEmbed]>,
    new_files: Option<&NewFiles>,
) -> anyhow::Result<bool> {
    let store = &state.store;
    if !store.is_bot(author).await? {
        return Ok(false);
    }
    let embeds = match new_embeds {
        Some(new) => embeds::any_visible(new),
        None => !store.embeds_for_messages(&[message_id]).await?.is_empty(),
    };
    let files = match new_files {
        Some(new) => !new.is_empty(),
        None => {
            let held = store.attachments_for_messages(&[message_id]).await?;
            !held.is_empty()
        }
    };
    Ok(embeds || files || !store.components_for_message(message_id).await?.is_empty())
}
