// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A launch message for a module's web app is temporary (decision 0149): once nobody has been in
//! the app for [`IDLE_MS`] the message is deleted like any other, with no member named as the one who did it.

use std::time::Duration;

use super::AppState;
use super::messages::message_forwards::publish_cascaded;
use crate::hub::{Event, MessageEvent};
use crate::store::now_ms;

/// How long an app may stand empty before its message goes.
pub const IDLE_MS: i64 = 10 * 60 * 1000;
const SWEEP_EVERY: Duration = Duration::from_secs(60);

pub(crate) fn spawn_sweep(state: AppState) {
    crate::sweeps::spawn_sweep(SWEEP_EVERY, move || {
        let state = state.clone();
        async move {
            if let Err(err) = sweep_at(&state, now_ms()).await {
                tracing::warn!(error = %err, "web app message sweep failed");
            }
        }
    });
}

/// Deletes every launch message whose app has been empty for [`IDLE_MS`] as of `now`; how many went.
pub async fn sweep_at(state: &AppState, now: i64) -> anyhow::Result<usize> {
    let relay = state.dock.web_relay();
    let mut removed = 0;
    for message in state.store.removable_web_app_messages().await? {
        let Some(vacated) = relay.idle_since(message.channel_id, &message.module_id) else {
            continue;
        };
        if now - vacated.max(message.created_at) < IDLE_MS {
            continue;
        }
        let outcome = state
            .store
            .delete_web_app_message(message.message_id)
            .await?;
        if !outcome.deleted {
            continue;
        }
        removed += 1;
        publish_cascaded(state, outcome.cascade).await;
        state.hub.publish(Event::Message(MessageEvent::Deleted {
            op_seq: outcome.op_seq,
            channel_id: message.channel_id,
            message_id: message.message_id,
            batch: None,
        }));
        for hex in outcome.freed_attachments {
            crate::blobs::release(&state.store, &state.media, &hex).await;
        }
    }
    Ok(removed)
}
