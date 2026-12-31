// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is in a voice room: `GET /channels/{id}/voice/roster` for one channel, and
//! `GET /voice/rosters` for every voice channel the caller may see, by the same rules.

use std::collections::HashMap;

use axum::extract::{Path, State};
use axum::http::request::Parts;
use axum::routing::get;
use axum::{Json, Router};
use futures_util::{StreamExt, TryStreamExt, stream};
use serde::Serialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Authed, Query, enforce};
use super::super::messages::parse_uuid;
use super::{TabParams, voice_calls, voice_one_call};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::presence::Visibility;
use crate::ratelimit::Class;
use crate::store::SessionContext;
use crate::voice::{RoomParticipant, VoiceDevice, VoiceError};

/// How many rooms of one answer are asked about at the SFU at once.
const ROOMS_AT_ONCE: usize = 8;

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/voice/roster", get(roster))
        .route("/voice/rosters", get(rosters))
}

#[derive(Serialize)]
struct RosterParticipantDto {
    user_id: String,
    display_name: String,
    is_sharing_screen: bool,
    has_video: bool,
    is_muted: bool,
    is_deafened: bool,
    /// When their raised hand went up, in unix milliseconds; absent while it is down.
    #[serde(skip_serializing_if = "Option::is_none")]
    hand_raised_at: Option<i64>,
    /// Whether this is the caller's own connection from the device asking, so a leftover of it never reads as another device.
    this_device: bool,
}

#[derive(Serialize)]
struct RosterResponse {
    participants: Vec<RosterParticipantDto>,
    call_age_ms: Option<i64>,
}

#[derive(Serialize)]
struct ChannelRosterDto {
    channel_id: String,
    #[serde(flatten)]
    roster: RosterResponse,
}

#[derive(Serialize)]
struct RostersResponse {
    channels: Vec<ChannelRosterDto>,
}

/// Who is in a channel's voice room, gated on `VIEW_CHANNEL` like reading its
/// messages. An unreachable SFU answers 503, since that is not an empty room.
async fn roster(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    Query(tab): Query<TabParams>,
    State(state): State<AppState>,
) -> Result<Json<RosterResponse>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let device = tab.device(ctx.device_id)?;

    let permissions = state
        .store
        .permissions_in_channel(ctx.user_id, channel_id)
        .await?;
    if !permissions.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::Forbidden);
    }

    let connected = match state.voice.list_participants_shared(channel_id).await {
        Ok(list) => list,
        Err(VoiceError::Unavailable) => return Err(no_voice()),
        Err(VoiceError::Internal(err)) => {
            tracing::warn!(%err, "could not list a channel's voice participants");
            return Err(ApiError::Unavailable);
        }
    };
    let visibilities = visibilities(&state, ctx.user_id, &connected).await?;
    let caller = (&ctx, &device);
    let response = shown(&state, caller, channel_id, connected, &visibilities).await?;
    Ok(Json(response))
}

/// Every voice channel the caller may see with who is in it, so an app asks once instead of once
/// for each. A room the SFU could not be asked about is left out rather than listed as empty.
async fn rosters(
    Authed(ctx): Authed,
    parts: Parts,
    Query(tab): Query<TabParams>,
    State(state): State<AppState>,
) -> Result<Json<RostersResponse>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    let device = tab.device(ctx.device_id)?;
    if !state.voice.is_enabled() {
        return Err(no_voice());
    }

    let channels = state.store.list_channels().await?;
    let ids: Vec<ChannelId> = channels
        .iter()
        .filter(|c| c.hosts_call())
        .map(|c| c.id)
        .collect();
    let held = state
        .store
        .permissions_in_channels(ctx.user_id, &ids)
        .await?;
    let sees = |id: &ChannelId| {
        held.get(id)
            .is_some_and(|p| p.contains(Permissions::VIEW_CHANNEL))
    };
    let state = &state;
    let rooms: Vec<(ChannelId, Vec<RoomParticipant>)> = stream::iter(ids.into_iter().filter(sees))
        .map(|id| async move {
            match state.voice.list_participants_shared(id).await {
                Ok(list) => Some((id, list)),
                Err(VoiceError::Unavailable) => None,
                Err(VoiceError::Internal(err)) => {
                    tracing::warn!(%err, "could not list a channel's voice participants");
                    None
                }
            }
        })
        .buffered(ROOMS_AT_ONCE)
        .filter_map(std::future::ready)
        .collect()
        .await;

    let everyone = rooms.iter().flat_map(|(_, list)| list);
    let visibilities = visibilities(state, ctx.user_id, everyone).await?;
    let caller = (&ctx, &device);
    let visibilities = &visibilities;
    let channels = stream::iter(rooms)
        .then(|(channel_id, connected)| async move {
            let roster = shown(state, caller, channel_id, connected, visibilities).await?;
            Ok::<_, ApiError>(ChannelRosterDto {
                channel_id: channel_id.to_string(),
                roster,
            })
        })
        .try_collect()
        .await?;
    Ok(Json(RostersResponse { channels }))
}

fn no_voice() -> ApiError {
    ApiError::NotConfigured("this server has no voice configured")
}

/// One batched lookup rather than one per participant; see `Store::presence_visibility_many`.
async fn visibilities<'a>(
    state: &AppState,
    caller: UserId,
    connected: impl IntoIterator<Item = &'a RoomParticipant>,
) -> Result<HashMap<UserId, Visibility>, ApiError> {
    let others: Vec<UserId> = connected
        .into_iter()
        .map(|p| p.user_id)
        .filter(|&id| id != caller)
        .collect();
    Ok(state.store.presence_visibility_many(&others).await?)
}

/// One room as `ctx` may see it. Hidden participants are left out for everyone but themselves,
/// and `call_age_ms` is computed over the shown list so it cannot betray one.
async fn shown(
    state: &AppState,
    (ctx, device): (&SessionContext, &VoiceDevice),
    channel_id: ChannelId,
    connected: Vec<RoomParticipant>,
    visibilities: &HashMap<UserId, Visibility>,
) -> Result<RosterResponse, ApiError> {
    let mut earliest_join: Option<i64> = None;
    let mut participants = Vec::with_capacity(connected.len());
    let my_device = state.voice.device_tag(channel_id, device.clone());
    for participant in connected {
        if participant.user_id != ctx.user_id
            && visibilities.get(&participant.user_id) == Some(&Visibility::Hidden)
        {
            continue;
        }
        earliest_join = earliest_join
            .into_iter()
            .chain(participant.joined_at_ms)
            .min();
        let this_device = participant.user_id == ctx.user_id
            && voice_one_call::is_device(&participant, my_device.as_deref(), ctx.device_id);
        participants.push(RosterParticipantDto {
            this_device,
            user_id: participant.user_id.to_string(),
            display_name: participant.display_name,
            is_sharing_screen: participant.is_sharing_screen,
            has_video: participant.has_video,
            is_muted: participant.is_muted,
            is_deafened: participant.is_deafened,
            hand_raised_at: participant.hand_raised_at,
        });
    }

    // An age rather than a start time, so a client with a skewed clock still reads the same call length.
    let call_age_ms = match earliest_join {
        Some(joined) => {
            let began = voice_calls::call_start(state, ctx.user_id, channel_id, joined).await?;
            Some((crate::store::now_ms() - began).max(0))
        }
        None => None,
    };
    Ok(RosterResponse {
        participants,
        call_age_ms,
    })
}
