// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What slim-m has no counterpart for and is not going to: Discord's shop, its game kit, stages
//! and the like. A list is empty, a thing by its number is unknown, and a wish to make one is
//! refused with the reason in words, so that whoever runs the bot can read it in its log.
//!
//! The reasons for each are in the table of `tests/it_discord/coverage.rs`.

use axum::extract::RawPathParams;
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::{MethodFilter, on};
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_discord::error::{self, Code};
use slimm_discord::ids::Snowflake;

use super::caller::Caller;
use crate::discord::Discord;
use crate::discord::fault::Answer;
use crate::ratelimit::Class;

#[derive(Clone, Copy)]
enum Says {
    /// None of them.
    Nothing,
    /// What Discord answers where the feature is off.
    Off(fn(Value) -> Value),
    Refuses(Code),
}

use Says::{Nothing, Off, Refuses};

const GET: MethodFilter = MethodFilter::GET;
const POST: MethodFilter = MethodFilter::POST;
const PUT: MethodFilter = MethodFilter::PUT;
const PATCH: MethodFilter = MethodFilter::PATCH;
const DELETE: MethodFilter = MethodFilter::DELETE;
const CHANGE: MethodFilter = PATCH.or(PUT).or(POST).or(DELETE);
const ANY: MethodFilter = CHANGE.or(GET);

const SHOP: Says = Refuses(error::never("slim-m has no shop."));
const SCAN: Says = Refuses(error::never(
    "slim-m does not scan messages; a bot can, with the MESSAGE_CONTENT intent.",
));
const TEMPLATE: Says = Refuses(error::never("slim-m has no server templates."));
const STAGE: Says = Refuses(error::never("slim-m has no stage channels."));
const LINKED: Says = Refuses(error::never("slim-m has no linked roles."));
const GAMES: Says = Refuses(error::never("slim-m has no part of Discord's game kit."));
const SIGN_IN: Says = Refuses(error::never("Nobody signs in to slim-m through Discord."));
const WIDGET: Says = Refuses(error::never("slim-m has no server widget."));
const WELCOME: Says = Refuses(error::never("slim-m has no welcome screen or onboarding."));
const ACTIVITY: Says = Refuses(error::never("slim-m has web apps instead of activities."));
const GROUP: Says = Refuses(error::never("People keep their own group conversations."));
const INVITED: Says = Refuses(error::never("An invite here is for whoever has its code."));
const REQUESTS: Says = Refuses(error::never("People decide who is let in."));
const STICKERS: Says = Refuses(error::never("slim-m has no stickers."));
const RAID: Says = Refuses(error::never("slim-m has no raid actions."));

fn onboarding(guild: Value) -> Value {
    json!({
        "guild_id": guild,
        "prompts": [],
        "default_channel_ids": [],
        "enabled": false,
        "mode": 0,
    })
}

const TABLE: &[(MethodFilter, &str, Says)] = &[
    (GET, "/applications/{app}/entitlements", Nothing),
    (POST, "/applications/{app}/entitlements", SHOP),
    (
        GET.or(DELETE),
        "/applications/{app}/entitlements/{id}",
        Refuses(error::UNKNOWN_ENTITLEMENT),
    ),
    (
        POST,
        "/applications/{app}/entitlements/{id}/consume",
        Refuses(error::UNKNOWN_ENTITLEMENT),
    ),
    (GET, "/skus/{sku}/subscriptions", Nothing),
    (GET, "/skus/{sku}/subscriptions/{id}", SHOP),
    (GET, "/applications/{app}/activity-instances/{id}", ACTIVITY),
    (POST, "/applications/{app}/attachment", ACTIVITY),
    (
        GET,
        "/applications/{app}/role-connections/metadata",
        Nothing,
    ),
    (PUT, "/applications/{app}/role-connections/metadata", LINKED),
    (
        PUT.or(DELETE),
        "/channels/{channel}/recipients/{user}",
        GROUP,
    ),
    (
        GET,
        "/guilds/templates/{code}",
        Refuses(error::UNKNOWN_TEMPLATE),
    ),
    (GET, "/guilds/{guild}/templates", Nothing),
    (POST, "/guilds/{guild}/templates", TEMPLATE),
    (
        PUT.or(PATCH).or(DELETE),
        "/guilds/{guild}/templates/{code}",
        Refuses(error::UNKNOWN_TEMPLATE),
    ),
    (GET, "/guilds/{guild}/auto-moderation/rules", Nothing),
    (POST, "/guilds/{guild}/auto-moderation/rules", SCAN),
    (
        GET.or(PATCH).or(DELETE),
        "/guilds/{guild}/auto-moderation/rules/{rule}",
        SCAN,
    ),
    (PUT, "/guilds/{guild}/incident-actions", RAID),
    (GET, "/guilds/{guild}/requests", REQUESTS),
    (PATCH, "/guilds/{guild}/requests/{request}", REQUESTS),
    (GET.or(PUT), "/invites/{code}/target-users", INVITED),
    (ANY, "/invites/{code}/target-users/{*rest}", INVITED),
    (
        GET,
        "/guilds/{guild}/new-member-welcome",
        Refuses(error::UNKNOWN_WELCOME),
    ),
    (GET, "/guilds/{guild}/onboarding", Off(onboarding)),
    (PUT, "/guilds/{guild}/onboarding", WELCOME),
    (
        GET,
        "/guilds/{guild}/welcome-screen",
        Refuses(error::UNKNOWN_WELCOME),
    ),
    (PATCH, "/guilds/{guild}/welcome-screen", WELCOME),
    (
        GET,
        "/guilds/{guild}/widget",
        Off(|_| json!({"enabled": false, "channel_id": null})),
    ),
    (PATCH, "/guilds/{guild}/widget", WIDGET),
    (
        GET,
        "/guilds/{guild}/widget.json",
        Refuses(error::WIDGET_OFF),
    ),
    (
        GET,
        "/guilds/{guild}/widget.png",
        Refuses(error::WIDGET_OFF),
    ),
    (
        GET,
        "/guilds/{guild}/vanity-url",
        Off(|_| json!({"code": null, "uses": 0})),
    ),
    (POST, "/stage-instances", STAGE),
    (
        GET.or(PATCH).or(DELETE),
        "/stage-instances/{channel}",
        Refuses(error::UNKNOWN_STAGE),
    ),
    (GET, "/guilds/{guild}/stickers", Nothing),
    (POST, "/guilds/{guild}/stickers", STICKERS),
    (
        GET.or(PATCH).or(DELETE),
        "/guilds/{guild}/stickers/{sticker}",
        Refuses(error::UNKNOWN_STICKER),
    ),
    (GET, "/stickers/{sticker}", Refuses(error::UNKNOWN_STICKER)),
    (GET, "/sticker-packs", Off(|_| json!({"sticker_packs": []}))),
    (
        GET,
        "/sticker-packs/{pack}",
        Refuses(error::UNKNOWN_STICKER_PACK),
    ),
    (GET, "/soundboard-default-sounds", Nothing),
    (GET, "/oauth2/@me", SIGN_IN),
    (GET, "/oauth2/keys", Off(|_| json!({"keys": []}))),
    (GET, "/oauth2/userinfo", SIGN_IN),
    (GET, "/users/@me/connections", SIGN_IN),
    (POST.or(PUT), "/lobbies", GAMES),
    (ANY, "/lobbies/{*rest}", GAMES),
    (CHANGE, "/partner-sdk/{*rest}", GAMES),
];

pub(super) fn routes() -> Router<Discord> {
    TABLE
        .iter()
        .fold(Router::new(), |all, (method, path, says)| {
            let says = *says;
            let answer = move |caller: Caller, params: RawPathParams| answer(caller, params, says);
            all.route(path, on(*method, answer))
        })
}

async fn answer(caller: Caller, params: RawPathParams, says: Says) -> Answer<Response> {
    let guild = params.iter().find(|(name, _)| *name == "guild");
    if let Some((_, id)) = guild {
        let id = Snowflake::parse(id).ok_or(error::UNKNOWN_GUILD)?;
        caller.guild(id).await?;
    }
    caller.charge(Class::AuthedRead)?;
    let body = match says {
        Nothing => json!([]),
        Off(what) => what(json!(caller.view.guild_id().await?)),
        Refuses(code) => return Err(code.into()),
    };
    Ok((StatusCode::OK, Json(body)).into_response())
}
