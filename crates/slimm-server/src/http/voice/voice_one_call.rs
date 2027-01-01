// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A member is on one call: a join the SFU reports ends their older call in any other room.
//! The SFU replaces a connection only within one room, so a second device joining another channel left the first one live.

use std::collections::HashSet;

use axum::http::StatusCode;

use super::super::AppState;
use super::super::error::ApiError;
use super::voice_take_out::take_out;
use crate::hub::{Event, VoiceRemovalReason};
use crate::ids::{ChannelId, DeviceId, UserId};
use crate::store::{CallChoice, SessionContext, now_ms};
use crate::voice::{RoomParticipant, VoiceDevice, VoiceError};

/// The `code` of a comeback refused because the member's call is somewhere else by now.
const ELSEWHERE_CODE: &str = "on_call_elsewhere";

/// The `code` of a comeback refused because a moderator removed the member from the call.
const REMOVED_CODE: &str = "removed_from_call";

/// The `code` of a comeback refused because the call ended under the member, as a ring does.
const ENDED_CODE: &str = "call_ended";

/// Settles the member's other calls after a join into `joined` at `joined_at_ms`.
///
/// The call the member chose last is the one kept. A join into it ends every call
/// the SFU lists as older, so a join reported late, after the member is already back in another
/// room, ends nothing. A join into any other room is a device walking back in on a token the SFU
/// renewed, and is itself removed. With no choice on record nothing is ended.
pub(super) async fn end_older_calls(
    state: &AppState,
    user_id: UserId,
    joined: ChannelId,
    joined_at_ms: Option<i64>,
) {
    let Some(joined_at_ms) = joined_at_ms else {
        return;
    };
    let elsewhere = calls_elsewhere(state, user_id, joined);
    // A bot is a program, and one may serve several calls at once.
    if elsewhere.is_empty() || state.store.is_bot(user_id).await.unwrap_or(true) {
        return;
    }
    let asked = match state.store.call_choice(user_id).await {
        Ok(choice) => choice.map(|choice| choice.channel_id),
        Err(err) => {
            tracing::warn!(%err, "could not read which call a member chose");
            None
        }
    };
    for channel_id in elsewhere {
        if !joined_before(state, user_id, channel_id, joined_at_ms).await {
            continue;
        }
        match asked {
            Some(asked) if asked == joined => end_call(state, user_id, channel_id).await,
            Some(_) => return end_call(state, user_id, joined).await,
            None => tracing::info!(
                %channel_id,
                "left a member on two calls: nothing on record says which they chose"
            ),
        }
    }
}

/// What a token request says about who asked for this join.
#[derive(Debug, Clone, Copy)]
pub(in crate::http) struct Comeback {
    /// The client rejoins by itself.
    pub automatic: bool,
    /// The client follows a move somebody made.
    pub moved: bool,
    /// The person pressed this long ago, and the server could not be asked until now.
    pub waited_ms: Option<u64>,
}

impl Comeback {
    /// Whether this request is the person choosing a call here, which is what gets recorded.
    pub fn is_a_press(self) -> bool {
        !self.automatic && !self.moved
    }
}

/// Refuses a join nobody has just asked for unless the call is still this device's: its person
/// chose this channel here and has not hung up since. With nothing on record the answer is no,
/// except to a move, which the server made itself on a call it had checked, and to a device that
/// is in the room right now, whose call is older than the record.
pub(in crate::http) async fn check_comeback(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    device: &VoiceDevice,
    comeback: Comeback,
) -> Result<(), ApiError> {
    let delayed = comeback.waited_ms;
    if comeback.is_a_press() && delayed.is_none() || state.store.is_bot(user_id).await? {
        return Ok(());
    }
    let mut choice = state.store.call_choice(user_id).await?;
    if choice.is_none()
        && comeback.automatic
        && is_in_room(state, user_id, channel_id, device).await
    {
        state.store.choose_call(user_id, channel_id, device).await?;
        choice = state.store.call_choice(user_id).await?;
    }
    let was_removed = choice
        .as_ref()
        .is_some_and(|choice| choice.channel_id == channel_id && choice.is_removal());
    let was_ended = choice
        .as_ref()
        .is_some_and(|choice| choice.channel_id == channel_id && choice.is_ended());
    let is_this_call = |choice: &CallChoice| holds(choice, channel_id, device);
    let stays_out = if comeback.automatic {
        !choice.as_ref().is_some_and(is_this_call)
    } else if comeback.moved {
        choice.as_ref().is_some_and(|choice| !is_this_call(choice))
    } else {
        // Only what was said after the press counts against it.
        let waited = i64::try_from(delayed.unwrap_or(0)).unwrap_or(i64::MAX);
        let pressed_at = now_ms().saturating_sub(waited);
        // A ring running out is nobody's word, so a press made before it still counts.
        choice.is_some_and(|choice| {
            !choice.is_ended()
                && choice.changed_at > pressed_at
                && (choice.hung_up_on.is_some() || choice.device != *device)
        })
    };
    if stays_out && was_removed {
        return Err(ApiError::Coded {
            status: StatusCode::CONFLICT,
            message: "this account was removed from the call",
            code: REMOVED_CODE,
        });
    }
    if stays_out && was_ended {
        return Err(ApiError::Coded {
            status: StatusCode::CONFLICT,
            message: "this call has ended",
            code: ENDED_CODE,
        });
    }
    if stays_out {
        return Err(ApiError::Coded {
            status: StatusCode::CONFLICT,
            message: "this account is on a call on another device",
            code: ELSEWHERE_CODE,
        });
    }
    Ok(())
}

/// Whether `device` holds the member's call in `channel_id` and was heard from there lately, so
/// what it asks for is its own connection back and it met the gates of the call already.
pub(super) async fn is_still_on(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    device: &VoiceDevice,
) -> Result<bool, ApiError> {
    if !state.voice.has_heartbeat(user_id, channel_id) {
        return Ok(false);
    }
    let choice = state.store.call_choice(user_id).await?;
    Ok(choice.is_some_and(|choice| holds(&choice, channel_id, device)))
}

fn holds(choice: &CallChoice, channel_id: ChannelId, device: &VoiceDevice) -> bool {
    choice.hung_up_on.is_none() && choice.channel_id == channel_id && choice.device == *device
}

/// Records that the member pressed Join here, and which device their call was taken over from.
pub(super) async fn choose(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    device: &VoiceDevice,
) -> Result<(), ApiError> {
    let before = state.store.call_choice(user_id).await?;
    state.store.choose_call(user_id, channel_id, device).await?;
    let before = before.filter(|choice| choice.hung_up_on.is_none());
    state.voice.left_behind().took_over(
        user_id,
        device.device_id,
        before.map(|choice| choice.device.device_id),
    );
    Ok(())
}

/// Records a hang-up, unless it comes from a device the call was taken over from: that one leaves
/// a call it no longer holds.
pub(super) async fn hang_up(
    state: &AppState,
    ctx: &SessionContext,
    channel_id: ChannelId,
    left_ms: u64,
) -> Result<(), ApiError> {
    if state.voice.left_behind().holds(ctx.user_id, ctx.device_id) {
        return Ok(());
    }
    state
        .store
        .hang_up_call(ctx.user_id, channel_id, ctx.device_id, left_ms)
        .await?;
    Ok(())
}

/// Whether the SFU lists this very device in `channel_id`. A room that cannot be read is a no.
async fn is_in_room(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    device: &VoiceDevice,
) -> bool {
    let Ok(listed) = state.voice.list_participants(channel_id).await else {
        return false;
    };
    let tag = state.voice.device_tag(channel_id, device.clone());
    listed
        .iter()
        .filter(|p| p.user_id == user_id)
        .any(|p| is_device(p, tag.as_deref(), device.device_id))
}

/// Takes the member out of `channel_id` when their connection there is one they have ended: they
/// hung up, or chose another call or device since. Answers whether it was.
///
/// The SDK reconnects on a renewed token without asking this server. With nothing on record, or a
/// room that cannot say which device it is, it stays. A hang-up on another device than the one
/// that holds the call takes nobody out: that is the computer put down a moment after the phone's
/// Join was pressed.
pub(super) async fn end_unchosen(state: &AppState, user_id: UserId, channel_id: ChannelId) -> bool {
    let choice = match state.store.call_choice(user_id).await {
        Ok(Some(choice)) => choice,
        Ok(None) => return false,
        Err(err) => {
            tracing::warn!(%err, "could not read which call a member chose");
            return false;
        }
    };
    if choice.is_ended() && choice.channel_id == channel_id {
        // Not announced: the announcement says another device took the call.
        take_out(state, channel_id, user_id, "their call had ended").await;
        return true;
    }
    if choice.hung_up_on == Some(choice.device.device_id) || choice.channel_id != channel_id {
        end_call(state, user_id, channel_id).await;
        return true;
    }
    let is_other_device = is_held_by_another(state, user_id, channel_id, &choice.device).await;
    if is_other_device {
        // Not announced: the device that holds this very call would take it for its own.
        take_out(
            state,
            channel_id,
            user_id,
            "their call is on another device",
        )
        .await;
    }
    is_other_device
}

async fn is_held_by_another(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    device: &VoiceDevice,
) -> bool {
    let Ok(listed) = state.voice.list_participants(channel_id).await else {
        return false;
    };
    let tag = state.voice.device_tag(channel_id, device.clone());
    listed
        .iter()
        .filter(|p| p.user_id == user_id)
        .any(|p| p.device_id.is_some() && !is_device(p, tag.as_deref(), device.device_id))
}

/// Whether `participant` is the connection of the device asking. A token minted before device
/// tags carried the raw id, and its call can outlive a deploy.
pub(in crate::http) fn is_device(
    participant: &RoomParticipant,
    tag: Option<&str>,
    device_id: DeviceId,
) -> bool {
    participant
        .device_id
        .as_deref()
        .is_some_and(|shown| Some(shown) == tag || shown == device_id.to_string())
}

/// The other channels the member is on a call in, by heartbeat or by the SFU's own word.
fn calls_elsewhere(state: &AppState, user_id: UserId, joined: ChannelId) -> HashSet<ChannelId> {
    let by_heartbeat = state
        .voice
        .calls()
        .into_iter()
        .filter(|(user, _)| *user == user_id)
        .map(|(_, channel)| channel);
    let by_webhook = state.voice.live_state().channels_of(user_id);
    by_heartbeat
        .chain(by_webhook)
        .filter(|channel| *channel != joined)
        .collect()
}

async fn joined_before(
    state: &AppState,
    user_id: UserId,
    channel_id: ChannelId,
    joined_at_ms: i64,
) -> bool {
    match state.voice.list_participants(channel_id).await {
        Ok(listed) => listed
            .iter()
            .filter(|p| p.user_id == user_id)
            .any(|p| p.joined_at_ms.is_some_and(|theirs| theirs < joined_at_ms)),
        Err(VoiceError::Unavailable) => false,
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, %channel_id, "could not check a member's other call as they joined a new one");
            false
        }
    }
}

async fn end_call(state: &AppState, user_id: UserId, channel_id: ChannelId) {
    if take_out(
        state,
        channel_id,
        user_id,
        "they hung up or joined another call",
    )
    .await
    {
        tracing::info!(
            %channel_id,
            "ended a call its member had left for another or hung up"
        );
        state.hub.publish(Event::VoiceRemoved {
            user_id,
            channel_id,
            reason: VoiceRemovalReason::OtherDevice,
        });
    }
}
