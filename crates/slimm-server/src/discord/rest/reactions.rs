// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reactions: adding the bot's own, taking it back, and who left one.

use axum::http::{Method, StatusCode};
use axum::routing::{delete, get, put};
use axum::{Json, Router};
use serde::Deserialize;
use slimm_discord::emoji::PartialEmoji;
use slimm_discord::error;
use slimm_discord::ids::Snowflake;
use slimm_discord::user::User;

use super::caller::{Ask, At, Caller};
use crate::arrange::Arrange as _;
use crate::discord::Discord;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::native::dto::Reactor;
use crate::discord::native::segment;
use crate::discord::view::native_reaction;
use crate::ids::UserId;
use crate::ratelimit::Class;

const PAGE: usize = 25;
const PAGE_MAX: usize = 100;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route(
            "/channels/{channel}/messages/{message}/reactions/{emoji}",
            get(people).delete(clear_one),
        )
        .route(
            "/channels/{channel}/messages/{message}/reactions",
            delete(clear),
        )
        .route(
            "/channels/{channel}/messages/{message}/reactions/{emoji}/{user}",
            delete(take),
        )
        .route(
            "/channels/{channel}/messages/{message}/reactions/{emoji}/@me",
            put(add).delete(remove),
        )
}

type Place = (Snowflake, Snowflake, String);

/// An emoji of an address, as it is stored here.
async fn native_name(caller: &Caller, emoji: &str) -> Answer<String> {
    let known = caller.view.every_emoji().await?;
    let emoji = native_reaction(&PartialEmoji::parse_path(emoji), &known);
    emoji.or_unknown(error::UNKNOWN_EMOJI)
}

/// The message, and the native address of one emoji on it.
async fn find(caller: &Caller, (channel, message, emoji): Place) -> Answer<String> {
    let (_, message) = caller.place(channel, message).await?;
    let emoji = native_name(caller, &emoji).await?;
    Ok(format!("/messages/{message}/reactions/{}", segment(&emoji)))
}

/// Takes reactions of others away; natively that is one address with what to take in the query.
async fn take_away(
    caller: &Caller,
    (channel, message): (Snowflake, Snowflake),
    what: String,
) -> Answer<StatusCode> {
    let (_, message) = caller.place(channel, message).await?;
    let path = format!("/messages/{message}/reactions{what}");
    let done = caller.native.done(Method::DELETE, &path, None::<&()>).await;
    done.or_unknown(error::UNKNOWN_MESSAGE)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn clear(caller: Caller, At(at): At<(Snowflake, Snowflake)>) -> Answer<StatusCode> {
    take_away(&caller, at, String::new()).await
}

async fn clear_one(caller: Caller, At((channel, message, emoji)): At<Place>) -> Answer<StatusCode> {
    let emoji = native_name(&caller, &emoji).await?;
    let what = format!("?emoji={}", segment(&emoji));
    take_away(&caller, (channel, message), what).await
}

async fn take(
    caller: Caller,
    At((channel, message, emoji, user)): At<(Snowflake, Snowflake, String, Snowflake)>,
) -> Answer<StatusCode> {
    // Somebody who left the server can still have left a reaction.
    let user = caller.view.ids().find_user(user).await?;
    let user = user.or_unknown(error::UNKNOWN_USER)?;
    if user == caller.view.bot() {
        return remove(caller, At((channel, message, emoji))).await;
    }
    let emoji = native_name(&caller, &emoji).await?;
    let what = format!("?emoji={}&user_id={user}", segment(&emoji));
    take_away(&caller, (channel, message), what).await
}

async fn add(caller: Caller, At(place): At<Place>) -> Answer<StatusCode> {
    let path = find(&caller, place).await?;
    let done = caller.native.done(Method::PUT, &path, None::<&()>).await;
    match done {
        Err(refused) if refused.status == StatusCode::BAD_REQUEST => {
            Err(error::UNKNOWN_EMOJI.into())
        }
        done => {
            done.or_unknown(error::UNKNOWN_MESSAGE)?;
            Ok(StatusCode::NO_CONTENT)
        }
    }
}

async fn remove(caller: Caller, At(place): At<Place>) -> Answer<StatusCode> {
    let path = find(&caller, place).await?;
    let done = caller.native.done(Method::DELETE, &path, None::<&()>).await;
    done.or_unknown(error::UNKNOWN_MESSAGE)?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct Page {
    after: Option<Snowflake>,
    limit: Option<usize>,
}

#[derive(Deserialize)]
struct Reactors {
    users: Vec<Reactor>,
    next_cursor: Option<String>,
}

/// In the order of their ids, as Discord pages them; the native list goes by time.
async fn people(
    mut caller: Caller,
    At((channel, message, emoji)): At<Place>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Vec<User>>> {
    let (_, message) = caller.place(channel, message).await?;
    let emoji = native_name(&caller, &emoji).await?;
    let store = caller.view.store();
    let left = store.reactions_for_message(message, caller.view.bot());
    let left = left.await?.into_iter().find(|one| one.emoji == emoji);
    let count = left.map_or(0, |one| usize::try_from(one.count).unwrap_or_default());
    // All of them are read whatever page is asked for, so all native pages are paid for.
    caller.charge_many(Class::AuthedRead, count.div_ceil(PAGE_MAX))?;
    caller.has_paid();
    let path = format!("/messages/{message}/reactions/{}", segment(&emoji));
    let mut found: Vec<User> = Vec::new();
    let mut native = caller
        .native
        .get::<Reactors>(&format!("{path}?limit={PAGE_MAX}"))
        .await;
    loop {
        let one = native.or_unknown(error::UNKNOWN_MESSAGE)?;
        caller
            .view
            .meet(one.users.iter().map(|reactor| reactor.user_id))
            .await?;
        for reactor in one.users {
            found.push(caller.view.user_or_gone(UserId(reactor.user_id)).await?);
        }
        let Some(cursor) = one.next_cursor else {
            break;
        };
        let next = format!("{path}?limit={PAGE_MAX}&after={}", segment(&cursor));
        native = caller.native.get(&next).await;
    }
    found.arrange_by_key(|user| user.id);
    let after = page.after.unwrap_or(Snowflake(0));
    let limit = page.limit.unwrap_or(PAGE).clamp(1, PAGE_MAX);
    let page = found.into_iter().filter(|user| user.id > after).take(limit);
    Ok(Json(page.collect()))
}
