// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where the live connection is.

use std::time::Instant;

use axum::routing::get;
use axum::{Json, Router};
use serde_json::{Value, json};

use super::caller::Caller;
use crate::discord::Discord;
use crate::discord::fault::Answer;
use crate::discord::gateway::{STARTS_A_DAY, STARTS_AT_ONCE};
use crate::discord::origin::Origin;
use crate::ratelimit::Class;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/gateway", get(gateway))
        .route("/gateway/bot", get(gateway_bot))
}

async fn gateway(headers: axum::http::HeaderMap) -> Json<Value> {
    Json(json!({"url": Origin::of(&headers).socket()}))
}

async fn gateway_bot(caller: Caller) -> Answer<Json<Value>> {
    caller.charge(Class::AuthedRead)?;
    let bot = caller.view.bot();
    let (left, over) = caller.discord.sessions.starts_left(bot, Instant::now());
    Ok(Json(json!({
        "url": caller.view.origin.socket(),
        "shards": 1,
        "session_start_limit": {
            "total": STARTS_A_DAY,
            "remaining": left,
            "reset_after": u64::try_from(over.as_millis()).unwrap_or(u64::MAX),
            "max_concurrency": STARTS_AT_ONCE,
        },
    })))
}
