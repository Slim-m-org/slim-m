// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One channel, thread or private conversation, and typing in it.

use axum::http::StatusCode;
use axum::routing::{get, post};
use axum::{Json, Router};
use slimm_discord::channel::Channel;
use slimm_discord::error;
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller};
use crate::discord::Discord;
use crate::discord::fault::Answer;
use crate::http::ws::bridge::type_in;
use crate::permissions::Permissions;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/channels/{channel}", get(channel))
        .route("/channels/{channel}/typing", post(typing))
}

async fn channel(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Channel>> {
    caller.charge(Class::AuthedRead)?;
    if let Some(category) = caller.view.category_at(id).await? {
        return Ok(Json(category));
    }
    let channel = caller.channel(id).await?;
    Ok(Json(caller.view.channel(&channel).await?))
}

async fn typing(caller: Caller, At(id): At<Snowflake>) -> Answer<StatusCode> {
    caller.charge(Class::AuthedRead)?;
    let channel = caller.channel(id).await?.id;
    let (app, bot) = (&caller.discord.app, caller.view.bot());
    let may = app
        .store
        .has_permission(bot, channel, Permissions::SEND_MESSAGES);
    if !may.await? {
        return Err(error::MISSING_PERMISSIONS.into());
    }
    type_in(app, caller.native.ctx(), channel.0).await;
    Ok(StatusCode::NO_CONTENT)
}
