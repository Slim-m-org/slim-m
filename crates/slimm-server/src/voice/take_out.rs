// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Taking somebody off a call, the same way whatever ends their place on it.

use super::{VoiceError, VoiceService, finish_answered_call};
use crate::hub::{Event, Hub};
use crate::ids::{ChannelId, UserId};
use crate::store::{Store, now_ms};

/// Takes `user_id` off the call in `channel_id` and gives a call nobody is left on its length.
///
/// The channel hears of it once the SFU has let go, so whoever then asks for the roster gets it without
/// them. An error says the SFU did not: the channel is not told, the rest on this side is done all the same.
pub(crate) async fn take_out(
    store: &Store,
    hub: &Hub,
    voice: &VoiceService,
    channel_id: ChannelId,
    user_id: UserId,
) -> Result<(), VoiceError> {
    let was_on = voice.forget_heartbeat_reporting_removed(user_id, channel_id);
    let removed = voice.remove_participant(channel_id, user_id).await;
    if was_on && removed.is_ok() {
        hub.publish(Event::VoiceActivityChanged { channel_id });
    }
    finish_answered_call(store, hub, voice, channel_id).await;
    removed
}

/// Writes down that `channel_id`'s call ended for `user_id`, so an app that missed it stays out.
/// Call it before anyone hears of the end; best effort, like [`take_out`].
pub(crate) async fn note_call_ended(store: &Store, channel_id: ChannelId, user_id: UserId) {
    if let Err(err) = store.end_call_for(user_id, channel_id, now_ms()).await {
        tracing::warn!(%err, %channel_id, "could not write down that a call ended");
    }
}
