// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The bot's application, which here is the bot itself under the same number.

use axum::extract::Request;
use axum::http::Method;
use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller};
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, OrUnknown};
use crate::hidden_chars::one_line;
use crate::ratelimit::Class;

/// Presence, members and message content, each marked as allowed for a small bot.
const INTENTS_ALLOWED: u64 = (1 << 13) | (1 << 15) | (1 << 19);

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/applications/@me", get(own).patch(change))
        .route("/applications/{app}", get(one).patch(change_one))
        .route("/oauth2/applications/@me", get(own))
}

/// Discord's limit; a person's own text about themselves is shorter, so a long one is cut.
const DESCRIPTION_MAX: usize = 400;
const ABOUT_MAX: usize = 190;

/// The fields that mean something here. The rest is about Discord's listing of applications,
/// its install page and its web addresses, and is taken without effect.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Change {
    description: Option<String>,
    interactions_endpoint_url: Option<String>,
}

/// An application's description is what its bot says about itself, on Discord as here.
async fn change(caller: Caller, request: Request) -> Answer<Json<Value>> {
    let change: Change = read_json(request).await?;
    let mut wrong = FieldErrors::default();
    let description = change.description.as_deref().unwrap_or("");
    wrong.length("description", description, 0, DESCRIPTION_MAX);
    if change
        .interactions_endpoint_url
        .is_some_and(|url| !url.is_empty())
    {
        let said = "This server sends interactions over the gateway only.";
        wrong.add("interactions_endpoint_url", "BASE_TYPE_BAD_VALUE", said);
    }
    wrong.done()?;
    if let Some(description) = &change.description {
        let about: String = one_line(description).chars().take(ABOUT_MAX).collect();
        // Cutting may leave half of a joined emoji, which the second pass takes away.
        let body = json!({"about": one_line(&about)});
        let done = caller.native.done(Method::PATCH, "/me", Some(&body));
        done.await?;
    }
    own(caller).await
}

/// A bot sees its own application and no other's.
async fn is_own(caller: &Caller, app: Snowflake) -> Answer<()> {
    if caller.view.ids().user(caller.view.bot()).await? != app {
        caller.charge(Class::AuthedRead)?;
        return Err(error::UNKNOWN_APPLICATION.into());
    }
    Ok(())
}

async fn one(caller: Caller, At(app): At<Snowflake>) -> Answer<Json<Value>> {
    is_own(&caller, app).await?;
    own(caller).await
}

async fn change_one(
    caller: Caller,
    At(app): At<Snowflake>,
    request: Request,
) -> Answer<Json<Value>> {
    is_own(&caller, app).await?;
    change(caller, request).await
}

async fn own(caller: Caller) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    let view = &caller.view;
    let bot = view
        .user(view.bot())
        .await?
        .or_unknown(error::UNKNOWN_APPLICATION)?;
    let person = view.person(view.bot()).await?;
    let description = person.and_then(|person| person.about.clone());
    let owner = match view.store().space_owner().await? {
        Some(owner) => view.user_or_gone(owner).await?,
        None => bot.clone(),
    };
    Ok(Json(json!({
        "id": bot.id, "name": bot.username, "icon": bot.avatar, "description": description.unwrap_or_default(),
        "bot": bot, "owner": owner, "team": null, "flags": INTENTS_ALLOWED,
        "flags_new": INTENTS_ALLOWED.to_string(), "type": null, "explicit_content_filter": 0,
        "approximate_user_install_count": 0, "approximate_user_authorization_count": 0,
        "eligible_oauth2_scopes": [],
        "bot_public": false, "bot_require_code_grant": false, "verify_key": "0".repeat(64),
        "approximate_guild_count": 1, "integration_types_config": {"0": {}},
        "redirect_uris": [], "interactions_endpoint_url": null, "role_connections_verification_url": null,
    })))
}
