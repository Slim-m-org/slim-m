// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! slim-m has no stickers. A bot that lists them finds none, and one that adds one is told that
//! the server takes no more, which every library already knows how to handle.

use axum::extract::Request;
use axum::http::StatusCode;
use axum::routing::get;
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_discord::error;
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller};
use crate::discord::Discord;
use crate::discord::fault::Answer;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    let one = get(unknown_here).patch(unknown_here).delete(unknown_here);
    Router::new()
        .route("/guilds/{guild}/stickers", get(list).post(create))
        .route("/guilds/{guild}/stickers/{sticker}", one)
        .route("/stickers/{sticker}", get(unknown))
        .route("/sticker-packs", get(packs))
        .route("/sticker-packs/{pack}", get(unknown_pack))
}

async fn list(caller: Caller, At(guild): At<Snowflake>) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    Ok(Json(json!([])))
}

/// The file is not read: there is nowhere to put it.
async fn create(caller: Caller, At(guild): At<Snowflake>, _: Request) -> Answer<StatusCode> {
    caller.charge(Class::Write)?;
    caller.guild(guild).await?;
    Err(error::TOO_MANY_STICKERS.into())
}

async fn unknown_here(
    caller: Caller,
    At((guild, _)): At<(Snowflake, Snowflake)>,
) -> Answer<StatusCode> {
    caller.charge(Class::AuthedRead)?;
    caller.guild(guild).await?;
    Err(error::UNKNOWN_STICKER.into())
}

async fn unknown(caller: Caller) -> Answer<StatusCode> {
    caller.charge(Class::AuthedRead)?;
    Err(error::UNKNOWN_STICKER.into())
}

async fn packs(caller: Caller) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    Ok(Json(json!({"sticker_packs": []})))
}

async fn unknown_pack(caller: Caller) -> Answer<StatusCode> {
    caller.charge(Class::AuthedRead)?;
    Err(error::UNKNOWN_STICKER_PACK.into())
}
