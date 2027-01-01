// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What ends with a deleted channel: the news of it, its board, its call and its transcripts.

use tokio::sync::OwnedMutexGuard;

use crate::hub::Event;
use crate::ids::ChannelId;
use crate::state::AppState;
use crate::voice::VoiceError;

/// Tells of a deleted channel with the private threads that went with it, and ends whatever
/// goes on there; `is_news` unless it was gone before.
pub(crate) async fn channel_is_gone(
    state: &AppState,
    (channel_id, private): (ChannelId, &[ChannelId]),
    is_news: bool,
    in_order: OwnedMutexGuard<()>,
) {
    crate::http::module_rooms::end_channel(state, channel_id);
    // Only a genuine delete is worth publishing; a retry changes nothing.
    if is_news {
        // They went with it, and are told of first, while clients still know where they were.
        for &channel_id in private {
            crate::http::module_rooms::end_channel(state, channel_id);
            state.hub.publish(Event::ChannelDeleted { channel_id });
        }
        state.hub.publish(Event::ChannelDeleted { channel_id });
    }
    drop(in_order);
    // Out of the turn, since a large board takes long to purge.
    if is_news {
        for &channel_id in private.iter().chain([&channel_id]) {
            state.store.purge_channel_canvas(channel_id).await;
        }
    }
    // After the news, which must not wait for a slow SFU, and before the purge of what the call said.
    end_voice_room(state, channel_id).await;
    if is_news {
        forget_transcripts_in_background(state, channel_id);
        for &thread in private {
            end_voice_room(state, thread).await;
            forget_transcripts_in_background(state, thread);
        }
    }
}

/// Purges a deleted channel's transcripts after the response; the sweep covers a failure.
pub(in crate::http) fn forget_transcripts_in_background(state: &AppState, channel_id: ChannelId) {
    let store = state.store.clone();
    crate::sleep::work::spawn("clean_up", async move {
        store.forget_call_transcripts(channel_id).await
    });
}

/// Ends any voice room the deleted channel was still hosting.
///
/// A LiveKit token is a bearer credential this server cannot revoke, so
/// deleting the channel row on its own left a live call running in a channel
/// that no longer existed, with every participant free to stay and anybody
/// holding an unexpired token free to rejoin it.
///
/// Called for every deleted channel rather than only a `voice` one, and on an
/// idempotent retry as well as a genuine delete: the end state this wants is
/// "no room", which is already true for a channel that never had one, and a
/// retry is the natural second chance if the first attempt could not reach
/// the SFU.
pub(in crate::http) async fn end_voice_room(state: &AppState, channel_id: ChannelId) {
    match state.voice.delete_room(channel_id).await {
        // No SFU configured at all: there is no room to end.
        Ok(()) | Err(VoiceError::Unavailable) => {}
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, "could not end the deleted channel's voice room");
        }
    }
}
