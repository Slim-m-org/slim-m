// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether a call is end-to-end encrypted, and who may come into one that is (decision 0171,
//! docs/call-encryption.md, sections 6 to 8). Settled when a call begins, never while it runs.

use axum::extract::{Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::get;
use axum::{Json, Router};
use serde::Serialize;

use super::super::AppState;
use super::super::error::ApiError;
use super::super::extract::{Authed, enforce};
use super::super::messages::parse_uuid;
use crate::config::EncryptedCalls;
use crate::ids::{ChannelId, UserId};
use crate::ratelimit::Class;
use crate::store::{Channel, DM_CHANNEL_KIND, TranscriptionMode};
use crate::voice::{Mode, NormalBecause, RunningCall};

const SWITCHED_OFF: &str = "this server has no encrypted calls";

pub fn routes() -> Router<AppState> {
    Router::new().route("/channels/{channel_id}/voice/encryption", get(show))
}

/// What a token's answer says about its call.
#[derive(Serialize)]
pub(super) struct CallModeDto {
    encrypted: bool,
    /// New for each call; part of every card in it.
    call_id: String,
    /// Why the call is a normal one: `channel`, `space`, `app` or `agreed`.
    #[serde(skip_serializing_if = "Option::is_none")]
    normal_because: Option<&'static str>,
}

impl From<RunningCall> for CallModeDto {
    fn from(call: RunningCall) -> Self {
        Self {
            encrypted: call.is_encrypted(),
            call_id: call.call_id.to_string(),
            normal_because: call.mode.map(NormalBecause::as_str),
        }
    }
}

#[derive(Serialize)]
struct EncryptionDto {
    encrypted: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    normal_because: Option<&'static str>,
    /// Whether this is about a running call rather than the next one.
    running: bool,
}

/// What the caller's app said about itself when it asked to join.
#[derive(Debug, Clone, Copy)]
pub(super) struct Joining {
    pub user_id: UserId,
    /// Whether the app can do the version of the formats this server knows.
    pub can_encrypt: bool,
    /// Whether its person agreed to a call that is not encrypted.
    pub agrees_to_normal: bool,
}

/// What a call here is or would be, for an app to show before joining.
async fn show(
    Authed(ctx): Authed,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<EncryptionDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::AuthedRead)?;
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let (_, channel) = super::join_rights(&state, ctx.user_id, channel_id).await?;
    if is_off(&state) {
        return Err(ApiError::NotConfigured(SWITCHED_OFF));
    }
    let running = state.voice.running_call(channel_id);
    let mode = match running {
        Some(call) => call.mode,
        None => wanted(&state, &channel).await?,
    };
    Ok(Json(EncryptionDto {
        encrypted: mode.is_none(),
        normal_because: mode.map(NormalBecause::as_str),
        running: running.is_some(),
    }))
}

fn is_off(state: &AppState) -> bool {
    state.voice.encrypted_calls().level() == EncryptedCalls::Off
}

/// What the next call here is to be, for an app that can encrypt.
async fn wanted(state: &AppState, channel: &Channel) -> Result<Mode, ApiError> {
    let is_wanted = channel.kind == DM_CHANNEL_KIND
        || channel.call_encrypted && state.voice.encrypted_calls().level() == EncryptedCalls::All;
    if !is_wanted {
        return Ok(Some(NormalBecause::Channel));
    }
    if !state.store.encrypted_calls_allowed().await? {
        return Ok(Some(NormalBecause::Space));
    }
    Ok(None)
}

/// The call `joining` comes into: the running one, or one that begins now. Refused with a reason
/// of its own when that call is encrypted and they cannot take part. `None` with the switch off.
///
/// For the last moment before a token is made, since it is what begins a call.
pub(super) async fn settle(
    state: &AppState,
    channel: &Channel,
    joining: Joining,
) -> Result<Option<RunningCall>, ApiError> {
    if is_off(state) {
        return Ok(None);
    }
    let is_bot = state.store.is_bot(joining.user_id).await?;
    if let Some(call) = state.voice.running_call(channel.id) {
        admit(state, channel, call.mode, joining, is_bot)?;
    }
    let mut mode = wanted(state, channel).await?;
    if mode.is_none() && channel.kind == DM_CHANNEL_KIND && !is_bot {
        if !joining.can_encrypt {
            mode = Some(NormalBecause::App);
        } else if joining.agrees_to_normal {
            mode = Some(NormalBecause::Agreed);
        }
    }
    if state.voice.running_call(channel.id).is_none() {
        admit(state, channel, mode, joining, is_bot)?;
    }
    let (call, is_new) = state.voice.begin_call(channel.id, mode);
    if is_new {
        if let Err(err) = state.store.record_running_call(&call).await {
            state.voice.encrypted_calls().end(channel.id);
            return Err(err.into());
        }
    } else {
        // Somebody else may have begun it since it was looked for.
        admit(state, channel, call.mode, joining, is_bot)?;
    }
    Ok(Some(call))
}

fn admit(
    state: &AppState,
    channel: &Channel,
    mode: Mode,
    joining: Joining,
    is_bot: bool,
) -> Result<(), ApiError> {
    if mode.is_some() {
        return Ok(());
    }
    let refused = |message, code| {
        Err(ApiError::Coded {
            status: StatusCode::CONFLICT,
            message,
            code,
        })
    };
    if is_bot {
        return refused(
            "Bots can't join end-to-end encrypted calls yet.",
            "bots_kept_out",
        );
    }
    if !joining.can_encrypt {
        if channel.kind == DM_CHANNEL_KIND {
            state
                .voice
                .encrypted_calls()
                .tell_kept_out(channel.id, joining.user_id);
        }
        return refused(
            "This call is end-to-end encrypted. Update the app to join; in a browser, open the installed app.",
            "call_is_encrypted",
        );
    }
    if !state
        .voice
        .encrypted_calls()
        .has_room(channel.id, joining.user_id)
    {
        return refused(
            "This call is full. Encrypted calls hold 50 people.",
            "encrypted_call_full",
        );
    }
    Ok(())
}

/// Refuses whatever needs the server to hear or speak in the call: captions, transcripts, modules
/// and spoken text. The one place that says so, whoever asks.
pub(in crate::http) fn refuse_server_ears(
    state: &AppState,
    channel_id: ChannelId,
) -> Result<(), ApiError> {
    if !state.voice.is_encrypted_call(channel_id) {
        return Ok(());
    }
    Err(ApiError::Coded {
        status: StatusCode::CONFLICT,
        message: "Not available in end-to-end encrypted calls.",
        code: "call_is_encrypted",
    })
}

/// Checks a channel's own switch as somebody sets it. Off is always taken.
pub(in crate::http) async fn check_channel_switch(
    state: &AppState,
    asked: Option<bool>,
) -> Result<(), ApiError> {
    if asked != Some(true) {
        return Ok(());
    }
    if state.voice.encrypted_calls().level() != EncryptedCalls::All {
        return Err(ApiError::NotConfigured(
            "this server has no encrypted voice channels",
        ));
    }
    if !state.store.encrypted_calls_allowed().await? {
        return Err(ApiError::Conflict(
            "this Space does not allow encrypted calls",
        ));
    }
    Ok(())
}

/// What a new channel with a call begins as: as asked, else encrypted wherever it can be, but not
/// in a Space that writes a transcript of every call.
pub(in crate::http) async fn switch_at_create(
    state: &AppState,
    asked: Option<bool>,
) -> Result<bool, ApiError> {
    check_channel_switch(state, asked).await?;
    if let Some(asked) = asked {
        return Ok(asked);
    }
    Ok(state.voice.encrypted_calls().level() == EncryptedCalls::All
        && state.store.encrypted_calls_allowed().await?
        && state.store.call_transcription().await? != TranscriptionMode::Always)
}
