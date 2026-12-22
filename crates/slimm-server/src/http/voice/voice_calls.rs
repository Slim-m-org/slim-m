// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /channels/{id}/voice/calls`: a voice channel's recent calls, worked
//! out from its recorded events (decision 0066), with what landed on the
//! canvas during each.

use std::collections::HashSet;

use axum::Router;
use axum::extract::{Path, State};
use axum::http::request::Parts;
use axum::routing::get;
use serde::{Deserialize, Serialize};

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Authed, Json, Query, enforce};
use super::super::messages::parse_uuid;
use crate::call_history::{Call, segment};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::presence::Visibility;
use crate::ratelimit::Class;
use crate::store::{CALL_HISTORY_RETENTION_DAYS, VoiceEvent, bucket_activity};
use crate::voice::{RoomParticipant, VoiceError};

const DEFAULT_CALLS: usize = 10;
const MAX_CALLS: usize = 30;

pub fn routes() -> Router<AppState> {
    Router::new().route("/channels/{channel_id}/voice/calls", get(list))
}

#[derive(Deserialize)]
struct ListParams {
    limit: Option<usize>,
    /// Only calls that started before this instant, to page back through the history.
    before: Option<i64>,
}

#[derive(Serialize)]
struct CallsDto {
    retention_days: i64,
    /// Live objects on the channel's canvas now.
    canvas_object_count: i64,
    calls: Vec<CallDto>,
}

#[derive(Serialize)]
struct CallDto {
    /// The transcript the server kept of this call, when the caller may read it.
    #[serde(skip_serializing_if = "Option::is_none")]
    transcript_id: Option<String>,
    /// Every transcript the server kept of this call, oldest first; a long call has several.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    transcript_ids: Vec<String>,
    started_at: i64,
    /// Null while the call is still going.
    ended_at: Option<i64>,
    events: Vec<EventDto>,
    canvas: Vec<CanvasDto>,
}

#[derive(Serialize)]
struct EventDto {
    at: i64,
    user_id: String,
    kind: &'static str,
}

#[derive(Serialize)]
struct CanvasDto {
    user_id: String,
    kind: String,
    first_at: i64,
    count: i64,
}

async fn list(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    Query(params): Query<ListParams>,
    State(state): State<AppState>,
) -> Result<Json<CallsDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let permissions = state
        .store
        .permissions_in_channel(ctx.user_id, channel_id)
        .await?;
    if !permissions.contains(Permissions::VIEW_CHANNEL) {
        return Err(ApiError::Forbidden);
    }
    let limit = params.limit.unwrap_or(DEFAULT_CALLS).clamp(1, MAX_CALLS);

    let all = state.store.voice_events(channel_id).await?;
    let hidden = hidden_from(&state, ctx.user_id, &all).await?;
    let events: Vec<VoiceEvent> = all
        .into_iter()
        .filter(|e| !hidden.contains(&e.user_id))
        .collect();
    let present: HashSet<UserId> = match state.voice.list_participants_shared(channel_id).await {
        Ok(list) => list.into_iter().map(|p| p.user_id).collect(),
        // Without an answer from the SFU, an open call reads as over.
        Err(VoiceError::Unavailable | VoiceError::Internal(_)) => HashSet::new(),
    };

    let listed: Vec<Call> = segment(&events, &present)
        .into_iter()
        .filter(Call::is_listed)
        .filter(|c| params.before.is_none_or(|before| c.started_at < before))
        .take(limit)
        .collect();
    let now = crate::store::now_ms();
    let span = (
        listed.iter().map(|c| c.started_at).min(),
        listed.iter().map(|c| c.ended_at.unwrap_or(now)).max(),
    );
    // A hidden board reports no activity and no objects, so the history says nothing about it (decision 0139).
    let canvas_open = state.store.channel_canvas_open(channel_id).await?;
    let placements = match span {
        (Some(from), Some(to)) if canvas_open => {
            state
                .store
                .canvas_placements_between(channel_id, from, to)
                .await?
        }
        _ => Vec::new(),
    };
    let transcripts = visible_transcripts(&state, ctx.user_id, channel_id).await?;
    let mut calls = Vec::new();
    for call in listed {
        let end = call.ended_at.unwrap_or(now);
        let canvas = bucket_activity(&placements, call.started_at, end)
            .into_iter()
            .filter(|a| !hidden.contains(&a.user_id))
            .map(|a| CanvasDto {
                user_id: a.user_id.to_string(),
                kind: a.kind,
                first_at: a.first_at,
                count: a.count,
            })
            .collect();
        let mut transcript_ids: Vec<String> = transcripts
            .iter()
            .filter(|(_, at)| *at >= call.started_at && *at <= end)
            .map(|(id, _)| id.to_string())
            .collect();
        transcript_ids.reverse();
        calls.push(CallDto {
            transcript_id: transcript_ids.last().cloned(),
            transcript_ids,
            started_at: call.started_at,
            ended_at: call.ended_at,
            events: call
                .events
                .iter()
                .map(|e| EventDto {
                    at: e.at,
                    user_id: e.user_id.to_string(),
                    kind: e.kind.as_str(),
                })
                .collect(),
            canvas,
        });
    }
    Ok(Json(CallsDto {
        retention_days: CALL_HISTORY_RETENTION_DAYS,
        canvas_object_count: match canvas_open {
            true => state.store.canvas_object_count(channel_id).await?,
            false => 0,
        },
        calls,
    }))
}

/// The `(id, started_at)` of this channel's transcripts, none when the caller may not read them.
async fn visible_transcripts(
    state: &AppState,
    viewer: UserId,
    channel_id: ChannelId,
) -> Result<Vec<(crate::ids::CallTranscriptId, i64)>, ApiError> {
    let held = state
        .store
        .permissions_in_channel(viewer, channel_id)
        .await?;
    if !held.contains(Permissions::VIEW_TRANSCRIPTS) {
        return Ok(Vec::new());
    }
    let since = crate::store::now_ms() - CALL_HISTORY_RETENTION_DAYS * 24 * 60 * 60 * 1000;
    Ok(state
        .store
        .call_transcripts_since(channel_id, since)
        .await?)
}

/// Everyone in this channel's history whose presence is hidden from
/// `viewer`, the same rule the live roster applies.
async fn hidden_from(
    state: &AppState,
    viewer: UserId,
    events: &[VoiceEvent],
) -> Result<HashSet<UserId>, ApiError> {
    let mut people: Vec<UserId> = events
        .iter()
        .map(|e| e.user_id)
        .filter(|&id| id != viewer)
        .collect();
    people.sort();
    people.dedup();
    let visibilities = state.store.presence_visibility_many(&people).await?;
    Ok(people
        .into_iter()
        .filter(|id| visibilities.get(id) == Some(&Visibility::Hidden))
        .collect())
}

/// When the call going on in `channel_id` began: the room's last move from empty to occupied in
/// the recorded history, so it holds when the starter leaves. `None` when the history shows no
/// open call, as before a webhook lands or on a deployment without one.
pub(super) async fn call_start(
    state: &AppState,
    viewer: UserId,
    channel_id: ChannelId,
    connected: &[RoomParticipant],
) -> Result<Option<i64>, ApiError> {
    if connected.is_empty() {
        return Ok(None);
    }
    let present: HashSet<UserId> = connected.iter().map(|p| p.user_id).collect();
    let cache = state.voice.roster_cache();
    let all = cache.voice_events(&state.store, channel_id).await?;
    let Some(call) = open_call(&all, &present) else {
        return Ok(None);
    };
    // The room was empty before this call, so leaving hidden people out can only start it later.
    let hidden = hidden_from(state, viewer, &call.events).await?;
    let shown: Vec<VoiceEvent> = call
        .events
        .into_iter()
        .filter(|e| !hidden.contains(&e.user_id))
        .collect();
    Ok(open_call(&shown, &present).map(|call| call.started_at))
}

/// The newest call in `events`, when it is still going.
fn open_call(events: &[VoiceEvent], present: &HashSet<UserId>) -> Option<Call> {
    segment(events, present)
        .into_iter()
        .next()
        .filter(|call| call.ended_at.is_none())
}
