// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Telling live clients that a thread's replies came or went.

use crate::hub::{Event, Hub, MessageEvent};
use crate::ids::ChannelId;
use crate::store::Store;

/// Publishes a `ThreadUpdated` frame when `channel_id` is a thread's own
/// channel, so a bystander watching the parent sees the reply count move
/// live. Best-effort: what moved the count is already committed.
pub(crate) async fn notify_reply(store: &Store, hub: &Hub, channel_id: ChannelId) {
    let parent = match store.thread_parent(channel_id).await {
        Ok(parent) => parent,
        Err(err) => {
            tracing::warn!(error = %err, "failed to resolve a thread's parent for a live update");
            return;
        }
    };
    let Some(parent) = parent else { return };
    let summary = match store
        .thread_summaries_for_messages(&[parent.parent_message_id])
        .await
    {
        Ok(rows) => rows.into_iter().next(),
        Err(err) => {
            tracing::warn!(error = %err, "failed to resolve a thread's reply summary for a live update");
            return;
        }
    };
    let Some((_, summary)) = summary else { return };
    hub.publish(Event::Message(MessageEvent::ThreadUpdated {
        channel_id: parent.parent_channel_id,
        parent_message_id: parent.parent_message_id,
        thread_channel_id: channel_id,
        reply_count: summary.reply_count,
        last_reply_at: summary.last_reply_at,
    }));
}
