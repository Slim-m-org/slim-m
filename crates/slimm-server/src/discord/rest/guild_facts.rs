// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a server can be asked besides itself: mostly things this one does not have.

use axum::http::StatusCode;
use axum::routing::get;
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_discord::error;
use slimm_discord::guild::{GuildPreview, REGION};
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller};
use crate::discord::Discord;
use crate::discord::fault::Answer;
use crate::permissions::Permissions;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/voice/regions", get(regions))
        .route("/guilds/{guild}/regions", get(guild_regions))
        .route("/guilds/{guild}/preview", get(preview))
        .route("/guilds/{guild}/widget", get(widget))
        .route("/guilds/{guild}/widget.json", get(no_widget))
        .route("/guilds/{guild}/widget.png", get(no_widget))
        .route("/guilds/{guild}/vanity-url", get(vanity))
        .route("/guilds/{guild}/welcome-screen", get(no_welcome_screen))
        .route("/guilds/{guild}/new-member-welcome", get(no_welcome_page))
        .route("/guilds/{guild}/onboarding", get(onboarding))
        .route("/guilds/{guild}/templates", get(templates))
}

async fn enter(caller: &Caller, guild: Snowflake) -> Answer<()> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await
}

/// For what there is shown to those who manage the server.
async fn enter_to_manage(caller: &Caller, guild: Snowflake) -> Answer<()> {
    enter(caller, guild).await?;
    let rights = caller
        .view
        .store()
        .base_permissions(caller.view.bot())
        .await?;
    match rights.contains(Permissions::MANAGE_SERVER) {
        true => Ok(()),
        false => Err(error::MISSING_PERMISSIONS.into()),
    }
}

/// The media server is where this server is, and there is no other.
fn the_region() -> Json<Value> {
    Json(json!([{
        "id": REGION, "name": "This server", "optimal": true,
        "deprecated": false, "custom": false,
    }]))
}

async fn regions(caller: Caller) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    Ok(the_region())
}

async fn guild_regions(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Value>> {
    enter(&caller, id).await?;
    Ok(the_region())
}

async fn preview(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<GuildPreview>> {
    enter(&caller, id).await?;
    Ok(Json(GuildPreview::from(
        caller.view.guild_with_counts().await?,
    )))
}

async fn widget(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Value>> {
    enter_to_manage(&caller, id).await?;
    Ok(Json(json!({"enabled": false, "channel_id": null})))
}

async fn no_widget(caller: Caller, At(id): At<Snowflake>) -> Answer<()> {
    enter(&caller, id).await?;
    Err(error::WIDGET_DISABLED.into())
}

async fn vanity(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Value>> {
    enter_to_manage(&caller, id).await?;
    Ok(Json(json!({"code": null, "uses": 0})))
}

async fn no_welcome_screen(caller: Caller, At(id): At<Snowflake>) -> Answer<()> {
    enter(&caller, id).await?;
    Err(error::UNKNOWN_WELCOME_SCREEN.into())
}

async fn no_welcome_page(caller: Caller, At(id): At<Snowflake>) -> Answer<StatusCode> {
    enter(&caller, id).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn onboarding(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Value>> {
    enter(&caller, id).await?;
    Ok(Json(json!({
        "guild_id": id, "prompts": [], "default_channel_ids": [], "enabled": false, "mode": 0,
    })))
}

async fn templates(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Value>> {
    enter_to_manage(&caller, id).await?;
    Ok(Json(json!([])))
}
