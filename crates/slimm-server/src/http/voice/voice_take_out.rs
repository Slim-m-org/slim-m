// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! [`crate::voice::take_out`] for a handler: beside a change already made, or as the request itself.

use super::super::AppState;
use super::super::error::ApiError;
use crate::ids::{ChannelId, UserId};
use crate::store::now_ms;
use crate::voice::{self, VoiceError};

/// Best effort, for a change that has already committed; `why` is for the log. Answers whether
/// the SFU let go of them.
pub(in crate::http) async fn take_out(
    state: &AppState,
    channel_id: ChannelId,
    user_id: UserId,
    why: &'static str,
) -> bool {
    let (store, hub, sfu) = (&state.store, &state.hub, &state.voice);
    match voice::take_out(store, hub, sfu, channel_id, user_id).await {
        Ok(()) => true,
        Err(VoiceError::Unavailable) => false,
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, %channel_id, why, "could not take somebody off a call");
            false
        }
    }
}

/// [`take_out`] for somebody whom only their own Join may bring back, also once the reason is over.
pub(in crate::http) async fn put_out(
    state: &AppState,
    channel_id: ChannelId,
    user_id: UserId,
    why: &'static str,
) -> bool {
    // First, so that an app that asks to come back at once is refused.
    let noted = state
        .store
        .remove_from_call(user_id, channel_id, now_ms())
        .await;
    if let Err(err) = noted {
        tracing::warn!(%err, %channel_id, why, "could not write down who was taken off a call");
    }
    take_out(state, channel_id, user_id, why).await
}

/// For a request that asks for just this. An SFU that cannot be reached is a 503, not a 500.
pub(super) async fn take_out_or_fail(
    state: &AppState,
    channel_id: ChannelId,
    user_id: UserId,
) -> Result<(), ApiError> {
    let (store, hub, sfu) = (&state.store, &state.hub, &state.voice);
    voice::take_out(store, hub, sfu, channel_id, user_id)
        .await
        .map_err(|err| match err {
            VoiceError::Unavailable => {
                ApiError::NotConfigured("this server has no voice configured")
            }
            VoiceError::Internal(err) => {
                tracing::warn!(%err, %channel_id, "could not take somebody off a call");
                ApiError::Unavailable
            }
        })
}
