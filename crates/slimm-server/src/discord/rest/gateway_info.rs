// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where the live connection is.

use axum::routing::get;
use axum::{Json, Router};
use serde_json::{Value, json};

use super::caller::Caller;
use crate::discord::Discord;
use crate::discord::fault::Answer;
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
    Ok(Json(json!({
        "url": caller.view.origin.socket(),
        "shards": 1,
        "session_start_limit": {
            "total": 1000, "remaining": 1000, "reset_after": 86_400_000, "max_concurrency": 1,
        },
    })))
}
