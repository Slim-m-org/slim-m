// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Pinned messages, at the old addresses and the new ones.

use axum::http::{Method, StatusCode};
use axum::routing::{get, put};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::error;
use slimm_discord::ids::Snowflake;
use slimm_discord::message::Message;
use slimm_discord::time::iso;

use super::caller::{Ask, At, Caller};
use crate::arrange::Arrange as _;
use crate::discord::Discord;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::native::dto::Pin;

const PAGE: usize = 50;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/channels/{channel}/pins", get(old_list))
        .route("/channels/{channel}/pins/{message}", put(pin).delete(unpin))
        .route("/channels/{channel}/messages/pins", get(list))
        .route(
            "/channels/{channel}/messages/pins/{message}",
            put(pin).delete(unpin),
        )
}

async fn pinned(caller: &Caller, channel: Snowflake) -> Answer<Vec<Pin>> {
    let channel = caller.channel(channel).await?.id;
    Ok(caller
        .native
        .get(&format!("/channels/{channel}/pins"))
        .await?)
}

async fn old_list(caller: Caller, At(channel): At<Snowflake>) -> Answer<Json<Vec<Message>>> {
    let pins = pinned(&caller, channel).await?;
    let messages = pins.into_iter().map(|pin| pin.message).collect();
    Ok(Json(caller.view.messages(messages).await?))
}

#[derive(Deserialize)]
struct Page {
    before: Option<String>,
    limit: Option<usize>,
}

/// Newest pin first; `before` is the moment the last one seen was pinned.
async fn list(
    caller: Caller,
    At(channel): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Value>> {
    let mut pins = pinned(&caller, channel).await?;
    pins.arrange_by_key(|pin| std::cmp::Reverse(pin.pinned_at));
    if let Some(before) = &page.before {
        pins.retain(|pin| iso(pin.pinned_at).as_str() < before.as_str());
    }
    let limit = page.limit.unwrap_or(PAGE).clamp(1, PAGE);
    let has_more = pins.len() > limit;
    pins.truncate(limit);
    let times: Vec<String> = pins.iter().map(|pin| iso(pin.pinned_at)).collect();
    let messages = pins.into_iter().map(|pin| pin.message).collect();
    let messages = caller.view.messages(messages).await?;
    let items = times.into_iter().zip(messages);
    let items = items.map(|(at, message)| json!({"pinned_at": at, "message": message}));
    Ok(Json(
        json!({"items": items.collect::<Vec<_>>(), "has_more": has_more}),
    ))
}

async fn pin(caller: Caller, At(place): At<(Snowflake, Snowflake)>) -> Answer<StatusCode> {
    set(&caller, place, Method::PUT).await
}

async fn unpin(caller: Caller, At(place): At<(Snowflake, Snowflake)>) -> Answer<StatusCode> {
    set(&caller, place, Method::DELETE).await
}

async fn set(
    caller: &Caller,
    (channel, message): (Snowflake, Snowflake),
    method: Method,
) -> Answer<StatusCode> {
    let (channel, message) = caller.place(channel, message).await?;
    let path = format!("/channels/{channel}/messages/{message}/pin");
    let done = caller.native.done(method, &path, None::<&()>).await;
    done.or_unknown(error::UNKNOWN_MESSAGE)?;
    Ok(StatusCode::NO_CONTENT)
}
