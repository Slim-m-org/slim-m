// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages: reading, sending, changing and deleting them.

use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::json;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::message::{Message, MessageBody};

use uuid::Uuid;

use super::caller::{Ask, At, Caller};
use crate::arrange::Arrange as _;
use crate::discord::Discord;
use crate::discord::compose::{change, draft, read, read_json};
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::native::dto;
use crate::ids::ChannelId;
use crate::ratelimit::Class;
use crate::store::now_ms;

const PAGE: i64 = 50;
const PAGE_MAX: i64 = 100;
const BULK_MAX: usize = 100;
/// The native route takes fewer at once than Discord's.
const BULK_CHUNK: usize = 64;
const BULK_AGE_MS: i64 = 14 * 24 * 60 * 60 * 1000;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/channels/{channel}/messages", get(list).post(send))
        .route(
            "/channels/{channel}/messages/bulk-delete",
            post(delete_many),
        )
        .route(
            "/channels/{channel}/messages/{message}",
            get(one).patch(edit).delete(delete),
        )
        .route(
            "/channels/{channel}/messages/{message}/crosspost",
            post(publish),
        )
}

#[derive(Deserialize)]
struct Page {
    limit: Option<i64>,
    before: Option<Snowflake>,
    after: Option<Snowflake>,
    around: Option<Snowflake>,
}

/// Where a message id stands in the channel. An id nobody has stands for its moment.
/// The flag says whether it is a message's own place, or the first one from that moment on.
async fn place(caller: &Caller, channel: ChannelId, id: Snowflake) -> Answer<(i64, bool)> {
    let store = caller.view.store();
    if let Some(message) = caller.view.ids().find_message(id).await?
        && let Some(place) = store.place_of_message(channel, message).await?
    {
        return Ok((place, true));
    }
    let moment = i64::try_from(id.unix_ms()).unwrap_or(i64::MAX);
    Ok((store.place_at_time(channel, moment).await?, false))
}

async fn list(
    caller: Caller,
    At(channel): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Vec<Message>>> {
    let channel = caller.channel(channel).await?.id;
    let limit = page.limit.unwrap_or(PAGE);
    if !(1..=PAGE_MAX).contains(&limit) {
        let said = "int value should be between 1 and 100.";
        return Err(FieldErrors::one("limit", "NUMBER_TYPE_MAX", said).into());
    }
    let mut path = format!("/channels/{channel}/messages?limit={limit}");
    if let Some(id) = page.around {
        path += &format!("&around={}", place(&caller, channel, id).await?.0);
    } else if let Some(id) = page.before {
        path += &format!("&before={}", place(&caller, channel, id).await?.0);
    } else if let Some(id) = page.after {
        // The first messages after it are the last ones before the place that ends them.
        let after = match place(&caller, channel, id).await? {
            (own, true) => own,
            (first, false) => first - 1,
        };
        let next = caller
            .view
            .store()
            .messages_after(channel, after, limit)
            .await?;
        let Some(last) = next.last() else {
            caller.charge(Class::AuthedRead)?;
            return Ok(Json(Vec::new()));
        };
        path = format!(
            "/channels/{channel}/messages?limit={}&before={}",
            next.len(),
            last + 1
        );
    }
    let messages: Vec<dto::Message> = caller.native.get(&path).await?;
    Ok(Json(caller.view.messages(messages).await?))
}

async fn one(
    caller: Caller,
    At((channel, message)): At<(Snowflake, Snowflake)>,
) -> Answer<Json<Message>> {
    let (channel, message) = caller.place(channel, message).await?;
    let path = format!("/channels/{channel}/messages/{message}");
    let found = caller.native.get::<dto::Message>(&path).await;
    let found = found.or_unknown(error::UNKNOWN_MESSAGE)?;
    Ok(Json(caller.view.message(found).await?))
}

async fn send(
    caller: Caller,
    At(channel): At<Snowflake>,
    request: Request,
) -> Answer<Json<Message>> {
    let channel = caller.channel(channel).await?.id;
    let (body, files) =
        read::<MessageBody>(request, (&caller.discord, &caller.native), channel).await?;
    let draft = draft(&caller.view, channel, body, files).await?;
    let sent = caller.bot().send(channel, draft, None).await?;
    let shown = caller.view.message(sent).await?;
    caller.after_its_event().await;
    Ok(Json(shown))
}

async fn edit(
    caller: Caller,
    At((channel, message)): At<(Snowflake, Snowflake)>,
    request: Request,
) -> Answer<Json<Message>> {
    let place = caller.place(channel, message).await?;
    let (body, files) =
        read::<MessageBody>(request, (&caller.discord, &caller.native), place.0).await?;
    let draft = change(&caller.view, place, body, files).await?;
    // What a bot said through its webhook is the webhook's to change.
    if !draft.is_only_flags() && caller.view.extras_of(place.1).await?.webhook.is_some() {
        return Err(error::EDIT_OTHERS_MESSAGE.into());
    }
    let changed = caller.bot().edit(place, draft, None).await?;
    Ok(Json(caller.view.message(changed).await?))
}

async fn delete(
    caller: Caller,
    At((channel, message)): At<(Snowflake, Snowflake)>,
) -> Answer<StatusCode> {
    let (channel, message) = caller.place(channel, message).await?;
    caller.bot().delete(channel, message).await?;
    caller.after_its_event().await;
    Ok(StatusCode::NO_CONTENT)
}

/// No server follows another here, so no channel is one whose messages can be passed on. Discord
/// says the same of every ordinary channel, and bots read the channel's type before they ask.
async fn publish(
    caller: Caller,
    At((channel, message)): At<(Snowflake, Snowflake)>,
) -> Answer<StatusCode> {
    caller.charge(Class::AuthedRead)?;
    let (channel, message) = caller.place(channel, message).await?;
    let found = caller.view.read_message(channel.0, message.0).await?;
    found.or_unknown(error::UNKNOWN_MESSAGE)?;
    Err(error::WRONG_CHANNEL_TYPE.into())
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Many {
    messages: Vec<Snowflake>,
}

async fn delete_many(
    mut caller: Caller,
    At(channel): At<Snowflake>,
    request: Request,
) -> Answer<StatusCode> {
    let channel = caller.channel(channel).await?.id;
    let Many { mut messages } = read_json(request).await?;
    messages.arrange();
    messages.dedup();
    if !(2..=BULK_MAX).contains(&messages.len()) {
        return Err(error::BULK_DELETE_COUNT.into());
    }
    let oldest = u64::try_from(now_ms() - BULK_AGE_MS).unwrap_or(0);
    if messages.iter().any(|id| id.unix_ms() < oldest) {
        return Err(error::BULK_DELETE_TOO_OLD.into());
    }
    let mut known = Vec::with_capacity(messages.len());
    for id in messages {
        known.extend(caller.view.ids().find_message(id).await?);
    }
    for chunk in known.chunks(BULK_CHUNK) {
        let path = format!("/channels/{channel}/messages/bulk-delete");
        let ids: Vec<Uuid> = chunk.iter().map(|id| id.0).collect();
        let body = json!({"message_ids": ids});
        caller.native.done(Method::POST, &path, Some(&body)).await?;
        caller.has_paid();
    }
    caller.after_its_event().await;
    Ok(StatusCode::NO_CONTENT)
}
