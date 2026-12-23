// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The wire shape of a forwarded message, and the two ends that produce it:
//! resolving an origin at send time, and attaching it to a page of messages
//! on the way out.
//!
//! Its own module rather than a section of [`super`], which is
//! already within seventy lines of the hard file ceiling, and because the
//! feature reads better in one piece than split across the send route, the
//! DTO and the enricher.
//!
//! Nothing here is reader-dependent, which is deliberate. An earlier shape
//! masked the origin's channel name for readers who could not see that
//! channel, and that cannot be done on the live path: `message.created` is
//! authorized per subscriber, so a masked field would mean a permission
//! query per recipient per forwarded message. Sending no name at all is both
//! cheaper and stricter - the client already holds its own channel list, so
//! it resolves a name it is entitled to and shows no origin for one it is
//! not. A name the reader cannot see never leaves the server.

use std::collections::HashMap;

use serde::Serialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::link_preview::LinkPreviews;
use super::super::own_pictures;
use crate::hub::{Event, MessageEvent};
use crate::ids::{MessageId, UserId};
use crate::permissions::Permissions;
use crate::store::{ForwardCascade, ForwardSource, ForwardSummary, Store};

/// What a message was forwarded from, or absent on a message that forwards
/// nothing.
///
/// A snapshot taken when the forward was sent, so a later edit does not
/// rewrite it. Deleting or ageing out the original removes the whole copy.
#[derive(Serialize, Clone)]
pub(crate) struct ForwardedDto {
    /// The original, for a client that wants to jump to it. An id the reader
    /// cannot reach is an id they cannot resolve either: it names no channel
    /// in their own list, so the jump is simply not offered.
    pub message_id: String,
    pub channel_id: String,
    /// The original's author. Null once that account is anonymized, the same
    /// convention `author_id` follows on a message.
    pub author_id: Option<String>,
    pub author_display_name: Option<String>,
    /// Lets a client build the author's avatar URL without a second lookup,
    /// and bust its cache when they change it.
    pub author_avatar_updated_at: Option<i64>,
    /// The original's own `webhook_username` and `webhook_avatar_token`, as on a message.
    pub webhook_username: Option<String>,
    pub webhook_avatar_token: Option<String>,
    /// When the original was sent, unix milliseconds - not when it was
    /// forwarded, which is the carrying message's own `created_at`.
    pub created_at: i64,
    /// What the original said when it was forwarded. A later edit to the
    /// original does not rewrite this; see the migration for why.
    pub content: String,
    /// The original was deleted or aged out. The snapshot fields are then
    /// blank and the client shows "original message was deleted" instead.
    pub removed: bool,
}

impl ForwardedDto {
    pub(crate) fn new(link_previews: &LinkPreviews, summary: ForwardSummary) -> Self {
        let picture = summary.webhook_picture.as_deref();
        Self {
            message_id: summary.origin.message_id.to_string(),
            channel_id: summary.origin.channel_id.to_string(),
            author_id: summary.origin.author_id.map(|id| id.to_string()),
            author_display_name: summary.author_display_name,
            author_avatar_updated_at: summary.author_avatar_updated_at,
            webhook_avatar_token: picture.and_then(|url| link_previews.embed_image_token(url)),
            webhook_username: summary.webhook_username,
            created_at: summary.origin.created_at,
            content: summary.origin.content,
            removed: summary.removed,
        }
    }
}

/// Resolves the message a send says it is forwarding, refusing anything the
/// sender cannot legitimately pass on.
///
/// A message the sender cannot see is refused as a bad target rather than a
/// forbidden one, so this cannot be used to probe whether a given id exists
/// in a channel they have no access to - the same stance the send route
/// takes on a channel that does not exist.
///
/// The permission check is against the channel the named message lives in,
/// never the origin it resolves to. Those differ when the named message is
/// itself a forward, and checking the origin there would make a forward
/// unforwardable by the very people it was sent to: they can see what was
/// passed on to them without being able to see where it started, which is
/// the ordinary case rather than an edge one.
pub(crate) async fn resolve(
    state: &AppState,
    sender: UserId,
    named_id: MessageId,
) -> Result<ForwardSource, ApiError> {
    let invalid = ApiError::BadRequest("forwarded_from_id must name a live message you can see");
    let Some(source) = state.store.forward_source(named_id).await? else {
        return Err(invalid);
    };
    if !state
        .store
        .has_permission(sender, source.named_in, Permissions::VIEW_CHANNEL)
        .await?
    {
        return Err(invalid);
    }
    Ok(source)
}

/// Batch-loads the forward carried by each message on a page, keyed by the
/// id of the message carrying it.
///
/// One query for the page, and none at all when nothing on it is a forward,
/// which is the ordinary case.
pub(crate) async fn for_messages(
    state: &AppState,
    message_ids: &[MessageId],
) -> anyhow::Result<HashMap<MessageId, ForwardedDto>> {
    let shown = |summary| ForwardedDto::new(&state.link_previews, summary);
    let summaries = summaries(&state.store, message_ids).await?;
    Ok(summaries
        .into_iter()
        .map(|(message_id, summary)| (message_id, shown(summary)))
        .collect())
}

/// What each message forwards, with this server's own pictures as they are now.
pub(crate) async fn summaries(
    store: &Store,
    message_ids: &[MessageId],
) -> anyhow::Result<Vec<(MessageId, ForwardSummary)>> {
    let mut found = store.forwards_for_messages(message_ids).await?;
    let pictures = found.iter_mut().map(|(_, one)| &mut one.webhook_picture);
    own_pictures::as_they_are(store, pictures).await?;
    Ok(found)
}

/// Tells live clients what became of the forwarded copies of a deleted
/// message, in whichever channels they live, then reclaims files they freed.
pub(in crate::http) async fn publish_cascaded(state: &AppState, cascade: ForwardCascade) {
    crate::forward_events::publish_detached(&state.store, &state.hub, &cascade.detached).await;
    let mut channels = Vec::new();
    for copy in cascade.deleted {
        state.hub.publish(Event::Message(MessageEvent::Deleted {
            op_seq: Some(copy.op_seq),
            channel_id: copy.channel_id,
            message_id: copy.message_id,
            batch: None,
        }));
        if copy.was_pinned {
            state.hub.publish(Event::Message(MessageEvent::Unpinned {
                channel_id: copy.channel_id,
                message_id: copy.message_id,
            }));
        }
        if !channels.contains(&copy.channel_id) {
            channels.push(copy.channel_id);
        }
        for hex in copy.freed_attachments {
            crate::blobs::release(&state.store, &state.media, &hex).await;
        }
    }
    for channel_id in channels {
        super::super::threads::notify_reply(state, channel_id).await;
    }
}
