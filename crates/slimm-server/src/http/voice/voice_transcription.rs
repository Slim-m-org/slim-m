// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server asking to transcribe a call, and the once-only notice that a
//! Space transcribes every call (decision 0113). Answering and stopping reuse
//! the call-audio routes; the session machine is the same one a module uses.

use std::collections::BTreeSet;

use axum::Router;
use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{get, post};
use serde::Serialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Authed, Json, enforce};
use super::voice_call_audio::{
    CallAudioDto, people_in_call, request_error, visible_view, voice_channel,
};
use crate::call_audio::{RequestError, runtime, transcript};
use crate::ids::{ChannelId, UserId};
use crate::ratelimit::Class;
use crate::store::{TranscriptionMode, VoiceCommands, now_ms};

pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/channels/{channel_id}/voice/transcript", post(ask))
        .route("/voice/transcription-notice", get(notice))
        .route("/voice/transcription-notice/ack", post(acknowledge))
}

#[derive(Serialize)]
struct NoticeDto {
    mode: &'static str,
    acknowledged: bool,
    /// Whether spoken marks are on, so the notice can say how to give one.
    voice_commands: bool,
    /// The wake phrase spoken marks start with.
    phrase: String,
}

async fn ask(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
    Path(channel): Path<String>,
) -> Result<Json<CallAudioDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    let channel = voice_channel(&state, ctx.user_id, &channel).await?;
    if !state.call_audio.is_enabled() {
        return Err(ApiError::NotConfigured(
            "this server has no call audio listener",
        ));
    }
    super::voice_encryption::refuse_server_ears(&state, channel)?;
    if state.store.call_transcription().await? != TranscriptionMode::OnRequest {
        return Err(ApiError::Conflict(
            "this Space does not transcribe calls on request",
        ));
    }
    let people = people_in_call(&state, channel).await;
    if !people.contains(&ctx.user_id) {
        return Err(ApiError::ForbiddenBecause("join the call first"));
    }
    let commands = state.store.voice_commands().await?;
    let began = state
        .call_audio
        .begin(
            (channel, transcript::subject(&commands)),
            ctx.user_id,
            &people,
            now_ms(),
        )
        .map_err(request_error)?;
    let view = visible_view(&state, ctx.user_id, &began).await;
    if !runtime::apply(&state, began).await {
        return Err(ApiError::Unavailable);
    }
    Ok(Json(CallAudioDto::of_session(view)))
}

/// Starts the `always` session when someone joins a call nobody is being heard in.
pub(super) async fn ensure_always(state: &AppState, channel: ChannelId, joiner: UserId) {
    ensure_always_for(state, channel, Some(joiner)).await;
}

/// Starts `always` sessions for the calls already running when the listener becomes ready,
/// which no join will announce: a restart of either side, or a join that came in too early.
pub(crate) async fn resume_always(state: &AppState) {
    let mut channels: BTreeSet<ChannelId> = state
        .voice
        .calls()
        .into_iter()
        .map(|(_, channel)| channel)
        .collect();
    match state.store.channels_with_open_voice_sessions().await {
        Ok(open) => channels.extend(open),
        Err(err) => tracing::warn!(%err, "could not list the calls to resume transcribing"),
    }
    for channel in channels {
        ensure_always_for(state, channel, None).await;
    }
}

/// Starts the next `always` session for a call whose last one ended on a limit.
pub(crate) async fn continue_always(state: &AppState, channel: ChannelId) {
    ensure_always_for(state, channel, None).await;
}

async fn ensure_always_for(state: &AppState, channel: ChannelId, joiner: Option<UserId>) {
    match state.store.call_transcription().await {
        Ok(TranscriptionMode::Always) => {}
        Ok(_) => return,
        Err(err) => {
            tracing::warn!(%err, "could not read the transcription mode");
            return;
        }
    }
    if !is_community_voice(state, channel).await || state.voice.is_encrypted_call(channel) {
        return;
    }
    let mut present = people_in_call(state, channel).await;
    if let Some(joiner) = joiner
        && !present.contains(&joiner)
    {
        present.push(joiner);
    }
    if present.is_empty() {
        return;
    }
    let commands = state.store.voice_commands().await.unwrap_or_else(|err| {
        tracing::warn!(%err, "could not read voice commands; the call starts without them");
        VoiceCommands {
            on: false,
            phrase: String::new(),
        }
    });
    let begun = state.call_audio.begin_always(
        (channel, transcript::subject(&commands)),
        &present,
        now_ms(),
    );
    match begun {
        Ok(outcome) => {
            runtime::apply(state, outcome).await;
        }
        Err(RequestError::AlreadyOn) => {
            if let Some(joiner) = joiner
                && let Some(outcome) = state.call_audio.joined(channel, joiner, now_ms())
            {
                runtime::apply(state, outcome).await;
            }
        }
        Err(err) => tracing::debug!(?err, "the call is not being transcribed"),
    }
}

/// A direct message call is never transcribed; only a community voice channel is.
async fn is_community_voice(state: &AppState, channel: ChannelId) -> bool {
    matches!(
        state.store.channel(channel).await,
        Ok(Some(c)) if c.hosts_call()
    )
}

async fn notice(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<Json<NoticeDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    let commands = state.store.voice_commands().await?;
    Ok(Json(NoticeDto {
        mode: state.store.call_transcription().await?.as_str(),
        acknowledged: state
            .store
            .transcription_notice_acknowledged(ctx.user_id)
            .await?,
        voice_commands: commands.on,
        phrase: commands.phrase,
    }))
}

async fn acknowledge(
    State(state): State<AppState>,
    parts: Parts,
    Authed(ctx): Authed,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    state
        .store
        .acknowledge_transcription_notice(ctx.user_id)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}
