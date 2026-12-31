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
use crate::arrange::Arrange as _;
use crate::call_history::{Call, began_at, segment};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::presence::Visibility;
use crate::ratelimit::Class;
use crate::store::{CALL_HISTORY_RETENTION_DAYS, CanvasPlacement, VoiceEvent, bucket_activity};
use crate::voice::VoiceError;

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

    // A hidden board reports no activity and no objects, so the history says nothing about it (decision 0139).
    let canvas_open = state.store.channel_canvas_open(channel_id).await?;
    let transcripts = visible_transcripts(&state, ctx.user_id, channel_id).await?;
    let mut candidates = segment(&events, &present);
    candidates.retain(|c| params.before.is_none_or(|before| c.started_at < before));
    let bots = bots_among(&state, &candidates).await?;
    let now = crate::store::now_ms();
    let placements = match page_span(&candidates, &bots, &transcripts, limit) {
        Some((from, to)) if canvas_open => {
            let mut placed = state
                .store
                .canvas_placements_between(channel_id, from, to.unwrap_or(now))
                .await?;
            placed.retain(|p| !hidden.contains(&p.user_id));
            placed
        }
        _ => Vec::new(),
    };
    // Filtered before `take`, so a page stays full.
    let listed: Vec<Call> = candidates
        .into_iter()
        .filter(|c| {
            c.is_listed(
                &bots,
                is_transcribed(c, &transcripts) || is_drawn_in(c, &placements),
            )
        })
        .take(limit)
        .collect();
    let mut calls = Vec::new();
    for call in listed {
        let end = call.ended_at.unwrap_or(now);
        let canvas = bucket_activity(&placements, call.started_at, end)
            .into_iter()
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

type Transcripts = [(crate::ids::CallTranscriptId, i64)];

fn is_transcribed(call: &Call, transcripts: &Transcripts) -> bool {
    let end = call.ended_at.unwrap_or(i64::MAX);
    transcripts
        .iter()
        .any(|(_, at)| *at >= call.started_at && *at <= end)
}

/// Whether anything in `placements` (oldest first) landed during the call.
fn is_drawn_in(call: &Call, placements: &[CanvasPlacement]) -> bool {
    let first = placements.partition_point(|p| p.at < call.started_at);
    let end = call.ended_at.unwrap_or(i64::MAX);
    placements.get(first).is_some_and(|p| p.at <= end)
}

/// The start and end (none while one is going on) of all that `limit` calls out of `calls`
/// (newest first) can reach, so one canvas read serves both picking the page and filling it.
fn page_span(
    calls: &[Call],
    bots: &HashSet<UserId>,
    transcripts: &Transcripts,
    limit: usize,
) -> Option<(i64, Option<i64>)> {
    let mut sure = 0;
    let mut span = None;
    for call in calls {
        let is_sure = call.is_listed(bots, is_transcribed(call, transcripts));
        if !is_sure && !call.needs_a_trace(bots) {
            continue;
        }
        let (_, to) = span.unwrap_or((call.started_at, call.ended_at));
        span = Some((call.started_at, to));
        sure += usize::from(is_sure);
        if sure == limit {
            break;
        }
    }
    span
}

/// Which of the people in `calls` are bots.
async fn bots_among(state: &AppState, calls: &[Call]) -> Result<HashSet<UserId>, ApiError> {
    let people: HashSet<UserId> = calls
        .iter()
        .flat_map(|c| c.events.iter().map(|e| e.user_id))
        .collect();
    let people: Vec<UserId> = people.into_iter().collect();
    Ok(state.store.bot_user_ids(&people).await?)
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
    people.arrange();
    people.dedup();
    let visibilities = state.store.presence_visibility_many(&people).await?;
    Ok(people
        .into_iter()
        .filter(|id| visibilities.get(id) == Some(&Visibility::Hidden))
        .collect())
}

/// When the call going on in `channel_id` began, from `earliest_join` of those `viewer` is shown
/// and the recorded history, so it holds when the starter leaves.
pub(super) async fn call_start(
    state: &AppState,
    viewer: UserId,
    channel_id: ChannelId,
    earliest_join: i64,
) -> Result<i64, ApiError> {
    let cache = state.voice.roster_cache();
    let all = cache.voice_events(&state.store, channel_id).await?;
    // Leaving hidden people out can only start it later, so there is nobody to look up.
    if began_at(all.iter(), earliest_join) == earliest_join {
        return Ok(earliest_join);
    }
    let hidden = hidden_from(state, viewer, &all).await?;
    let shown = all.iter().filter(|e| !hidden.contains(&e.user_id));
    Ok(began_at(shown, earliest_join))
}
