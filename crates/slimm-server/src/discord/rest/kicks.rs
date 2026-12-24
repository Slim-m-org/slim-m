// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Kicking one member, or everybody without a role who has not been here for some days.

use std::collections::HashMap;

use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use serde::{Deserialize, Deserializer};
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::bans::{refused, remove};
use super::caller::{Ask, At, Caller};
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::Answer;
use crate::discord::view::MEMBERS_PER_CALL;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::now_ms;

const DAY_MS: i64 = 86_400_000;
const NATIVE_BULK: usize = 64;

pub(super) fn routes() -> Router<Discord> {
    Router::new().route("/guilds/{guild}/prune", get(preview).post(prune))
}

pub(super) async fn kick(
    caller: Caller,
    At((guild, user)): At<(Snowflake, Snowflake)>,
) -> Answer<StatusCode> {
    caller.guild(guild).await?;
    let user = caller.member(user).await?;
    caller.not_itself(user)?;
    let body = json!({"reason": caller.reason, "may_return": true});
    let path = format!("/members/{user}/removal");
    let done = caller.native.done(Method::PUT, &path, Some(&body)).await;
    done.map_err(refused)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
#[serde(default)]
struct Prune {
    days: i64,
    #[serde(deserialize_with = "some_roles")]
    include_roles: Vec<Snowflake>,
    #[serde(deserialize_with = "truth")]
    compute_prune_count: bool,
}

/// discord.py writes the word into the body too.
fn truth<'de, D: Deserializer<'de>>(from: D) -> Result<bool, D::Error> {
    let said = Value::deserialize(from)?;
    Ok(said == true
        || said
            .as_str()
            .is_some_and(|word| word.eq_ignore_ascii_case("true")))
}

impl Default for Prune {
    fn default() -> Self {
        Self {
            days: 7,
            include_roles: Vec::new(),
            compute_prune_count: true,
        }
    }
}

/// A list, or in an address the same with commas.
fn some_roles<'de, D: Deserializer<'de>>(from: D) -> Result<Vec<Snowflake>, D::Error> {
    let ids = match Value::deserialize(from)? {
        Value::String(text) => text.split(',').map(|id| json!(id.trim())).collect(),
        Value::Array(ids) => ids,
        _ => Vec::new(),
    };
    let ids = ids.into_iter().filter(|id| *id != "" && !id.is_null());
    ids.map(serde_json::from_value)
        .collect::<Result<_, _>>()
        .map_err(serde::de::Error::custom)
}

#[derive(Deserialize)]
struct Seen {
    user_id: Uuid,
    last_online_at: Option<i64>,
}

/// Members with no role but the ones named who were last here before then. The owner and
/// bots are never among them, on Discord because a bot always has a role.
async fn idle(caller: &Caller, ask: &Prune) -> Answer<Vec<UserId>> {
    if !(1..=30).contains(&ask.days) {
        let said = "int value should be between 1 and 30.";
        return Err(FieldErrors::one("days", "NUMBER_TYPE_MAX", said).into());
    }
    let store = caller.view.store();
    let mine = store.base_permissions(caller.view.bot()).await?;
    if !mine.contains(Permissions::KICK_MEMBERS) {
        return Err(error::MISSING_PERMISSIONS.into());
    }
    // Everybody is read, so every native page of the list is paid for.
    let everybody = usize::try_from(store.member_count().await?).unwrap_or_default();
    caller.charge_many(Class::AuthedRead, everybody.div_ceil(MEMBERS_PER_CALL))?;
    let mut ignored = Vec::new();
    for role in &ask.include_roles {
        ignored.push(caller.role(*role).await?.id.0);
    }
    let seen: Vec<Seen> = caller.native.get("/members/last-online").await?;
    let seen: HashMap<Uuid, Option<i64>> = seen
        .into_iter()
        .map(|one| (one.user_id, one.last_online_at))
        .collect();
    let everyone = store.everyone_role_id().await?;
    let owner = store.space_owner().await?;
    let since = now_ms() - ask.days * DAY_MS;
    let mut idle = Vec::new();
    for person in caller.view.member_people(None, usize::MAX).await? {
        let mut roles = person.role_ids.iter();
        let roleless = roles.all(|role| Some(*role) == everyone || ignored.contains(role));
        let last = seen.get(&person.id).copied().flatten();
        let away = last.unwrap_or(person.created_at) < since;
        if roleless && away && !person.is_bot && owner != Some(UserId(person.id)) {
            idle.push(UserId(person.id));
        }
    }
    Ok(idle)
}

async fn preview(
    caller: Caller,
    At(guild): At<Snowflake>,
    Ask(ask): Ask<Prune>,
) -> Answer<Json<Value>> {
    caller.guild(guild).await?;
    let found = idle(&caller, &ask).await?;
    Ok(Json(json!({"pruned": found.len()})))
}

async fn prune(caller: Caller, At(guild): At<Snowflake>, request: Request) -> Answer<Json<Value>> {
    caller.guild(guild).await?;
    let ask: Prune = read_json(request).await?;
    let how = json!({"reason": caller.reason, "may_return": true});
    let mut pruned = 0;
    for some in idle(&caller, &ask).await?.chunks(NATIVE_BULK) {
        let out = remove(&caller.native, some, &how).await?;
        pruned += out.into_iter().filter(|out| *out).count();
    }
    Ok(Json(
        json!({"pruned": ask.compute_prune_count.then_some(pruned)}),
    ))
}
