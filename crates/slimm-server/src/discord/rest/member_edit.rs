// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Changing a member: their name here, their roles, their timeout and their place in a call.

use axum::extract::Request;
use axum::http::Method;
use axum::routing::patch;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::member::Member;
use slimm_discord::time;

use super::caller::{At, Caller, present};
use super::member_roles;
use super::voice_states::{self, VoiceChange};
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, OrUnknown};
use crate::ids::UserId;
use crate::store::{MAX_TIMEOUT_MS, now_ms};

/// Discord's own limit for a name on a server.
const NICK_MAX: usize = 32;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/guilds/{guild}/members/@me", patch(edit_own))
        .route("/guilds/{guild}/members/@me/nick", patch(rename_own))
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Change {
    #[serde(deserialize_with = "present")]
    nick: Option<Option<String>>,
    #[serde(deserialize_with = "present")]
    roles: Option<Option<Vec<Snowflake>>>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    mute: Option<bool>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    deaf: Option<bool>,
    #[serde(deserialize_with = "present")]
    channel_id: Option<Option<Snowflake>>,
    #[serde(deserialize_with = "present")]
    communication_disabled_until: Option<Option<String>>,
}

impl Change {
    /// The timeout asked for, in seconds from now; 0 ends one.
    fn timeout(&self) -> Answer<Option<i64>> {
        let Some(until) = &self.communication_disabled_until else {
            return Ok(None);
        };
        let Some(until) = until else {
            return Ok(Some(0));
        };
        let field = "communication_disabled_until";
        let Some(at) = time::parse(until) else {
            let said = "Could not parse timestamp. Should be ISO8601.";
            return Err(FieldErrors::one(field, "DATE_TIME_TYPE_PARSE", said).into());
        };
        let left = at - now_ms();
        // A bot whose clock runs ahead may ask for a little more than the longest one.
        if left > MAX_TIMEOUT_MS + CLOCK_SLACK_MS {
            let said = "The timeout must end within the next 28 days.";
            return Err(FieldErrors::one(field, "NUMBER_TYPE_MAX", said).into());
        }
        let seconds = left.clamp(0, MAX_TIMEOUT_MS) as u64;
        Ok(Some(seconds.div_ceil(1000) as i64))
    }
}

const CLOCK_SLACK_MS: i64 = 60_000;

/// Several changes in one request are made one after another; a refusal leaves those before it.
pub(super) async fn edit(
    mut caller: Caller,
    At((guild, user)): At<(Snowflake, Snowflake)>,
    request: Request,
) -> Answer<Json<Member>> {
    caller.guild(guild).await?;
    let change: Change = read_json(request).await?;
    let user = caller.member(user).await?;
    let timeout = change.timeout()?;
    if let Some(roles) = &change.roles {
        member_roles::replace(&caller, user, roles.as_deref().unwrap_or_default()).await?;
    }
    if let Some(nick) = &change.nick {
        rename(&caller, user, nick.as_deref()).await?;
        caller.has_paid();
    }
    if let Some(seconds) = timeout {
        silence(&caller, user, seconds).await?;
        caller.has_paid();
    }
    let voice = VoiceChange {
        mute: change.mute,
        deaf: change.deaf,
        channel: change.channel_id,
    };
    voice_states::change(&caller, user, &voice).await?;
    member_now(&caller, user).await
}

async fn member_now(caller: &Caller, user: UserId) -> Answer<Json<Member>> {
    let member = caller.look_again().member(user).await?;
    member.map(Json).or_unknown(error::UNKNOWN_MEMBER)
}

/// `None` and an empty name give back the account's own.
async fn rename(caller: &Caller, user: UserId, nick: Option<&str>) -> Answer<()> {
    let nick = nick.map(str::trim).filter(|nick| !nick.is_empty());
    let path = format!("/members/{user}/nickname");
    let done = match nick {
        Some(nick) => {
            let mut wrong = FieldErrors::default();
            wrong.length("nick", nick, 0, NICK_MAX);
            wrong.done()?;
            let body = json!({"nickname": nick});
            caller.native.done(Method::PUT, &path, Some(&body)).await
        }
        None => {
            let gone = caller.native.done(Method::DELETE, &path, None::<&()>);
            gone.await
        }
    };
    done.or_unknown(error::UNKNOWN_MEMBER)
}

async fn silence(caller: &Caller, user: UserId, seconds: i64) -> Answer<()> {
    caller.not_itself(user)?;
    let path = format!("/members/{user}/timeout");
    let done = match seconds {
        0 => {
            let lift = caller.native.done(Method::DELETE, &path, None::<&()>);
            lift.await
        }
        _ => {
            let body = json!({"duration_seconds": seconds, "reason": caller.reason});
            caller.native.done(Method::PUT, &path, Some(&body)).await
        }
    };
    done.or_unknown(error::UNKNOWN_MEMBER)
}

/// Of its own membership a bot may change the name; pictures belong to the account here.
#[derive(Default, Deserialize)]
#[serde(default)]
struct OwnChange {
    #[serde(deserialize_with = "present")]
    nick: Option<Option<String>>,
}

async fn change_own(caller: &Caller, guild: Snowflake, request: Request) -> Answer<Member> {
    caller.guild(guild).await?;
    let change: OwnChange = read_json(request).await?;
    let own = caller.view.bot();
    if let Some(nick) = &change.nick {
        rename(caller, own, nick.as_deref()).await?;
    }
    Ok(member_now(caller, own).await?.0)
}

async fn edit_own(
    caller: Caller,
    At(guild): At<Snowflake>,
    request: Request,
) -> Answer<Json<Member>> {
    Ok(Json(change_own(&caller, guild, request).await?))
}

/// The older address for the same, still used by discord.py; it answers with the name alone.
async fn rename_own(
    caller: Caller,
    At(guild): At<Snowflake>,
    request: Request,
) -> Answer<Json<Value>> {
    let own = change_own(&caller, guild, request).await?;
    Ok(Json(json!({"nick": own.nick})))
}
