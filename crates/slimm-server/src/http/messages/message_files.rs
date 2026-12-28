// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A new list of files for a message its bot edits.

use std::sync::Arc;

use super::super::AppState;
use super::super::attachment_ids::parse_attachment_ids;
use super::super::error::ApiError;
use crate::components::layout::{self, Piece};
use crate::hub::{Event, MessageEvent};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::permissions::Permissions;
use crate::store::{AttachmentSummary, SendError};

/// The files the message is to have, those it keeps among them.
pub(super) struct NewFiles {
    /// As they were asked for, and the same as stored.
    pub(super) names: Vec<String>,
    ids: Vec<Vec<u8>>,
    spoilers: Vec<Vec<u8>>,
    /// Those a layout of the same edit shows, and those of them it hides.
    placed: (Vec<String>, Vec<String>),
}

impl NewFiles {
    pub(super) fn is_empty(&self) -> bool {
        self.ids.is_empty()
    }

    /// A file is hidden or shown as `layout` has it, whatever mark it came with.
    pub(super) fn follow(&mut self, layout: &[Piece]) {
        let placed = layout::files(layout).into_iter().map(str::to_owned);
        self.placed = (placed.collect(), layout::covered_files(layout));
    }
}

/// The list an edit asks for, taken from a bot alone; a person's is dropped, as with embeds.
/// ATTACH_FILES is only needed for a file the message does not have yet.
pub(super) async fn honored_for_edit(
    state: &AppState,
    author: UserId,
    (channel_id, message_id): (ChannelId, MessageId),
    asked: Option<Vec<String>>,
    spoilers: &[String],
) -> Result<Option<NewFiles>, ApiError> {
    let Some(asked) = asked else { return Ok(None) };
    if !state.store.is_bot(author).await? {
        return Ok(None);
    }
    let files = NewFiles {
        ids: parse_attachment_ids(&asked)?,
        spoilers: parse_attachment_ids(spoilers)?,
        names: asked,
        placed: Default::default(),
    };
    if adds_any(state, message_id, &files).await? {
        let needed = Permissions::ATTACH_FILES;
        super::super::write_refusal::require(state, author, channel_id, needed).await?;
    }
    Ok(Some(files))
}

/// Whether the edit puts a file on the message that it does not have yet.
pub(super) async fn adds_any(
    state: &AppState,
    message_id: MessageId,
    files: &NewFiles,
) -> anyhow::Result<bool> {
    let held = of_message(state, message_id).await?;
    let is_new = |id: &String| !held.iter().any(|file| file.id == *id);
    Ok(files.names.iter().any(is_new))
}

async fn of_message(state: &AppState, id: MessageId) -> anyhow::Result<Vec<AttachmentSummary>> {
    let found = state.store.attachments_for_messages(&[id]).await?;
    Ok(found
        .into_iter()
        .next()
        .map(|(_, files)| files)
        .unwrap_or_default())
}

/// Tells everybody the message's files as they now stand.
pub(super) async fn tell(
    state: &AppState,
    (channel_id, message_id): (ChannelId, MessageId),
) -> anyhow::Result<Vec<AttachmentSummary>> {
    let now = of_message(state, message_id).await?;
    let changed = MessageEvent::AttachmentsChanged {
        channel_id,
        message_id,
        attachments: Arc::new(now.clone()),
    };
    state.hub.publish(Event::Message(changed));
    Ok(now)
}

/// Puts the new list in place and tells everybody, with the files of nobody else gone from disk.
pub(super) async fn replace(
    state: &AppState,
    author: UserId,
    (channel_id, message_id): (ChannelId, MessageId),
    files: &NewFiles,
) -> Result<Vec<AttachmentSummary>, ApiError> {
    let replaced = state
        .store
        .replace_message_attachments(message_id, author, &files.ids, &files.spoilers)
        .await
        .map_err(SendError::from)?;
    let freed = replaced.ok_or(ApiError::NotFound("message not found"))?;
    let (placed, covered) = &files.placed;
    let placed: Vec<&str> = placed.iter().map(String::as_str).collect();
    let marks = state
        .store
        .set_attachment_spoilers(message_id, &placed, covered);
    marks.await?;
    let now = tell(state, (channel_id, message_id)).await?;
    for hex in freed {
        crate::blobs::release(&state.store, &state.media, &hex).await;
    }
    Ok(now)
}
