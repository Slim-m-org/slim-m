// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The server itself: its settings, channels, roles and emoji, to read.

use std::collections::BTreeMap;

use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::channel::Channel;
use slimm_discord::emoji::Emoji;
use slimm_discord::error;
use slimm_discord::guild::Guild;
use slimm_discord::ids::Snowflake;
use slimm_discord::permissions;
use slimm_discord::role::Role;

use super::caller::{Ask, At, Caller, switch};
use crate::discord::Discord;
use crate::discord::fault::{Answer, OrUnknown};
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/guilds/{guild}", get(guild))
        .route("/guilds/{guild}/preview", get(preview))
        .route("/guilds/{guild}/permissions/member/{user}", get(rights_of))
        .route("/guilds/{guild}/permissions/role/{role}", get(rights_with))
        .route("/guilds/{guild}/channels", get(channels))
        .route("/guilds/{guild}/threads/active", get(threads))
        .route("/guilds/{guild}/roles", get(roles))
        .route("/guilds/{guild}/roles/member-counts", get(role_counts))
        .route("/guilds/{guild}/roles/{role}", get(role))
        .route("/guilds/{guild}/emojis", get(emojis))
        .route("/guilds/{guild}/emojis/{emoji}", get(emoji))
}

/// Pays for the read and refuses another server's number.
async fn enter(caller: &Caller, guild: Snowflake) -> Answer<()> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await
}

#[derive(Deserialize)]
struct WithCounts {
    #[serde(default, deserialize_with = "switch")]
    with_counts: bool,
}

async fn guild(
    caller: Caller,
    At(id): At<Snowflake>,
    Ask(asked): Ask<WithCounts>,
) -> Answer<Json<Guild>> {
    enter(&caller, id).await?;
    Ok(Json(match asked.with_counts {
        true => caller.view.guild_with_counts().await?,
        false => caller.view.guild().await?,
    }))
}

async fn preview(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Value>> {
    enter(&caller, id).await?;
    let guild = caller.view.guild_with_counts().await?;
    Ok(Json(json!({
        "id": guild.id, "name": guild.name, "icon": guild.icon,
        "description": guild.description, "home_header": guild.home_header,
        "splash": guild.splash, "discovery_splash": guild.discovery_splash,
        "features": guild.features, "emojis": guild.emojis, "stickers": guild.stickers,
        "approximate_member_count": guild.approximate_member_count,
        "approximate_presence_count": guild.approximate_presence_count,
    })))
}

fn rights(slim: i64) -> Json<Value> {
    Json(json!({"permissions": permissions::resolved(slim).to_string()}))
}

/// What a member may do in the server, from all of their roles.
async fn rights_of(
    caller: Caller,
    At((id, user)): At<(Snowflake, Snowflake)>,
) -> Answer<Json<Value>> {
    #[derive(Deserialize)]
    struct Held {
        permissions: i64,
    }
    caller.guild(id).await?;
    let user = caller.member(user).await?;
    let path = format!("/members/{user}/permissions");
    let held: Held = caller.native.get(&path).await?;
    Ok(rights(held.permissions))
}

/// What somebody with this one role may do in the server.
async fn rights_with(
    caller: Caller,
    At((id, role)): At<(Snowflake, Snowflake)>,
) -> Answer<Json<Value>> {
    caller.guild(id).await?;
    let role = caller.role(role).await?;
    caller.charge(Class::AuthedRead)?;
    let all = caller.view.roles().await?;
    let everyone = all.iter().find(|role| role.is_everyone);
    let everyone = everyone.map_or(0, |role| role.permissions.bits());
    Ok(rights(role.permissions.bits() | everyone))
}

async fn channels(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Vec<Channel>>> {
    enter(&caller, id).await?;
    Ok(Json(caller.view.guild_channels().await?))
}

async fn threads(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Value>> {
    enter(&caller, id).await?;
    let threads = caller.view.guild_threads().await?;
    Ok(Json(
        json!({"threads": threads, "members": [], "has_more": false}),
    ))
}

async fn roles(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Vec<Role>>> {
    enter(&caller, id).await?;
    Ok(Json(caller.view.all_roles().await?))
}

/// The everyone role is left out, as on Discord.
async fn role_counts(
    caller: Caller,
    At(id): At<Snowflake>,
) -> Answer<Json<BTreeMap<Snowflake, i64>>> {
    enter(&caller, id).await?;
    let mut counts = BTreeMap::new();
    let all = caller.view.store().list_roles_with_member_counts().await?;
    for one in all.into_iter().filter(|one| !one.role.is_everyone) {
        let role = caller.view.ids().role(one.role.id).await?;
        counts.insert(role, one.member_count);
    }
    Ok(Json(counts))
}

async fn role(caller: Caller, At((id, role)): At<(Snowflake, Snowflake)>) -> Answer<Json<Role>> {
    enter(&caller, id).await?;
    let all = caller.view.all_roles().await?;
    let found = all.into_iter().find(|known| known.id == role);
    found.map(Json).or_unknown(error::UNKNOWN_ROLE)
}

async fn emojis(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Vec<Emoji>>> {
    enter(&caller, id).await?;
    Ok(Json(caller.view.all_emoji().await?))
}

async fn emoji(caller: Caller, At((id, emoji)): At<(Snowflake, Snowflake)>) -> Answer<Json<Emoji>> {
    enter(&caller, id).await?;
    let all = caller.view.all_emoji().await?;
    let found = all.into_iter().find(|known| known.id == emoji);
    found.map(Json).or_unknown(error::UNKNOWN_EMOJI)
}
