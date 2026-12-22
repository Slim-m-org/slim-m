// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What becomes of a message whose text was a command: it is gone at once, seen by nobody.
//!
//! It is stored first, because the client that sent it waits for a stored message and a
//! retry has to find it. The client drops it when it learns of the deletion.

use super::super::AppState;
use crate::hub::{Event, MessageEvent};
use crate::ids::UserId;
use crate::store::Message;

pub(super) async fn take_back(
    state: &AppState,
    message: &Message,
    author: UserId,
) -> anyhow::Result<()> {
    let outcome = state.store.delete_message(message.id, author).await?;
    if outcome.deleted {
        state.hub.publish(Event::Message(MessageEvent::Deleted {
            op_seq: outcome.op_seq,
            channel_id: message.channel_id,
            message_id: message.id,
        }));
    }
    Ok(())
}
