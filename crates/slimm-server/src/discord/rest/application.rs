// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The bot's application, which here is the bot itself under the same number.

use axum::routing::get;
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_discord::error;
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller};
use crate::discord::Discord;
use crate::discord::fault::{Answer, OrUnknown};
use crate::ratelimit::Class;

/// Presence, members and message content, each marked as allowed for a small bot.
const INTENTS_ALLOWED: u64 = (1 << 13) | (1 << 15) | (1 << 19);

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/applications/@me", get(own))
        .route("/applications/{app}", get(one))
        .route("/oauth2/applications/@me", get(own))
}

/// A bot sees its own application and no other's.
async fn one(caller: Caller, At(app): At<Snowflake>) -> Answer<Json<Value>> {
    if caller.view.ids().user(caller.view.bot()).await? != app {
        caller.charge(Class::AuthedRead)?;
        return Err(error::UNKNOWN_APPLICATION.into());
    }
    own(caller).await
}

async fn own(caller: Caller) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    let view = &caller.view;
    let bot = view
        .user(view.bot())
        .await?
        .or_unknown(error::UNKNOWN_APPLICATION)?;
    let owner = match view.store().space_owner().await? {
        Some(owner) => view.user_or_gone(owner).await?,
        None => bot.clone(),
    };
    Ok(Json(json!({
        "id": bot.id, "name": bot.username, "icon": bot.avatar, "description": "",
        "bot": bot, "owner": owner, "team": null, "flags": INTENTS_ALLOWED,
        "flags_new": INTENTS_ALLOWED.to_string(), "type": null, "explicit_content_filter": 0,
        "approximate_user_install_count": 0, "approximate_user_authorization_count": 0,
        "eligible_oauth2_scopes": [],
        "bot_public": false, "bot_require_code_grant": false, "verify_key": "0".repeat(64),
        "approximate_guild_count": 1, "integration_types_config": {"0": {}},
        "redirect_uris": [], "interactions_endpoint_url": null, "role_connections_verification_url": null,
    })))
}
