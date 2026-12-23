// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is in a call, and moving, putting out, muting and deafening them.

use axum::http::{Method, StatusCode};
use axum::routing::{get, put};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::channel::VOICE;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::guild::REGION;
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller};
use super::spot::Spot;
use crate::discord::Discord;
use crate::discord::channel_extras::ChannelExtras;
use crate::discord::fault::{Answer, OrUnknown};
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::VoiceSilence;

const STATUS_MAX: usize = 500;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/voice/regions", get(everywhere))
        .route("/guilds/{guild}/regions", get(regions))
        .route(
            "/guilds/{guild}/voice-states/@me",
            get(own).patch(no_stages),
        )
        .route(
            "/guilds/{guild}/voice-states/{user}",
            get(one).patch(no_stages),
        )
        .route("/channels/{channel}/voice-status", put(status))
}

#[derive(Deserialize)]
struct Status {
    status: Option<String>,
}

/// The line people see under a voice channel there is the channel's topic here.
async fn status(
    caller: Caller,
    At(id): At<Snowflake>,
    Json(wanted): Json<Status>,
) -> Answer<StatusCode> {
    let spot = Spot::at(&caller, id).await?;
    let line = wanted.status.unwrap_or_default();
    let mut wrong = FieldErrors::default();
    wrong.length("status", &line, 0, STATUS_MAX);
    wrong.done()?;
    let (store, bot) = (caller.view.store(), caller.view.bot());
    let held = match &spot {
        Spot::Channel(channel) => store.permissions_in_channel(bot, channel.id).await?,
        _ => Permissions::NONE,
    };
    if !held.contains(Permissions::MANAGE_CHANNELS) {
        caller.charge(Class::Write)?;
        return Err(error::MISSING_PERMISSIONS.into());
    }
    if spot.show(&caller.view).await?.kind != VOICE {
        caller.charge(Class::Write)?;
        return Err(error::WRONG_CHANNEL_TYPE.into());
    }
    let body = json!({"topic": ChannelExtras::default().keep_topic(&line)});
    let place = spot.address();
    let done = caller.native.done(Method::PATCH, &place, Some(&body));
    done.await.or_unknown(error::UNKNOWN_CHANNEL)?;
    Ok(StatusCode::NO_CONTENT)
}

/// Calls run on this server alone, which is the one region there is.
fn region() -> Json<Value> {
    Json(json!([{
        "id": REGION, "name": "This server",
        "optimal": true, "custom": true, "deprecated": false,
    }]))
}

async fn everywhere(caller: Caller) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    Ok(region())
}

async fn regions(caller: Caller, At(guild): At<Snowflake>) -> Answer<Json<Value>> {
    caller.guild(guild).await?;
    everywhere(caller).await
}

async fn shown(caller: &Caller, user: UserId) -> Answer<Json<Value>> {
    let channel = caller.view.call_of(user).await?;
    let channel = channel.or_unknown(error::UNKNOWN_VOICE_STATE)?;
    Ok(Json(caller.view.voice_state(user, Some(channel)).await?))
}

async fn own(caller: Caller, At(guild): At<Snowflake>) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    shown(&caller, caller.view.bot()).await
}

async fn one(caller: Caller, At((guild, user)): At<(Snowflake, Snowflake)>) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    let user = caller.view.ids().find_user(user).await?;
    shown(&caller, user.or_unknown(error::UNKNOWN_USER)?).await
}

/// These two only ask for the floor of a stage, and this server has no stages.
async fn no_stages(caller: Caller) -> Answer<StatusCode> {
    caller.charge(Class::AuthedRead)?;
    Err(error::WRONG_CHANNEL_TYPE.into())
}

/// The voice part of a member edit.
#[derive(Default)]
pub(super) struct VoiceChange {
    pub(super) mute: Option<bool>,
    pub(super) deaf: Option<bool>,
    /// `Some(None)` puts them out of the call.
    pub(super) channel: Option<Option<Snowflake>>,
}

/// As on Discord, only somebody in a call can be moved or muted.
pub(super) async fn change(caller: &Caller, user: UserId, wanted: &VoiceChange) -> Answer<()> {
    let is_silence = wanted.mute.is_some() || wanted.deaf.is_some();
    if !is_silence && wanted.channel.is_none() {
        return Ok(());
    }
    let to = match wanted.channel.flatten() {
        Some(channel) => Some(caller.channel(channel).await?.id),
        None => None,
    };
    let Some(from) = caller.view.call_of(user).await? else {
        caller.charge(Class::AuthedRead)?;
        return Err(error::NOT_IN_VOICE.into());
    };
    if is_silence {
        caller.not_itself(user)?;
        let VoiceSilence { muted, deafened } = caller.view.silence(user).await?;
        let body = json!({
            "muted": wanted.mute.unwrap_or(muted),
            "deafened": wanted.deaf.unwrap_or(deafened),
            "reason": caller.reason,
        });
        let path = format!("/members/{user}/voice-silence");
        let done = caller.native.done(Method::PUT, &path, Some(&body)).await;
        done.or_unknown(error::UNKNOWN_MEMBER)?;
    }
    let path = format!("/channels/{from}/voice/participants/{user}");
    // Free after a silence, which was paid for.
    let native = match is_silence {
        true => caller.native.lookup(),
        false => caller.native.clone(),
    };
    match (wanted.channel, to) {
        (None, _) => Ok(()),
        (Some(_), Some(to)) if to == from => Ok(()),
        (Some(_), Some(to)) => {
            let body = json!({"to_channel_id": to.to_string()});
            let done = native
                .done(Method::POST, &format!("{path}/move"), Some(&body))
                .await;
            Ok(done?)
        }
        (Some(_), None) => {
            let done = native
                .done(Method::POST, &format!("{path}/kick"), None::<&()>)
                .await;
            Ok(done?)
        }
    }
}
