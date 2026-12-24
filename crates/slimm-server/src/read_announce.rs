// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moving an account's read marker and telling its other devices, for callers that hold a
//! `Store` and a `Hub` rather than the HTTP state.

use crate::hub::{Event, Hub};
use crate::ids::{ChannelId, UserId};
use crate::store::{Sent, Store};

/// Advances `user_id`'s marker in `channel_id` and fans the stored marker out to that account's
/// own sessions. A mark that moves nothing publishes nothing: the frame wakes every socket.
/// Returns whether the marker moved.
pub(crate) async fn advance_and_announce(
    store: &Store,
    hub: &Hub,
    user_id: UserId,
    channel_id: ChannelId,
    seq: i64,
) -> anyhow::Result<bool> {
    let moved = store.mark_read(user_id, channel_id, seq).await?;
    if let Some(last_read_seq) = moved {
        announce(hub, user_id, channel_id, last_read_seq);
    }
    Ok(moved.is_some())
}

/// Tells the author's own sessions that a send moved their marker, which the store did in the
/// send's own transaction.
pub(crate) fn announce_author_read(hub: &Hub, author_id: UserId, sent: &Sent) {
    if let Some(last_read_seq) = sent.author_read {
        announce(hub, author_id, sent.message.channel_id, last_read_seq);
    }
}

fn announce(hub: &Hub, user_id: UserId, channel_id: ChannelId, last_read_seq: i64) {
    hub.publish(Event::ReadStateChanged {
        user_id,
        channel_id,
        last_read_seq,
        manually_unread: false,
    });
}
