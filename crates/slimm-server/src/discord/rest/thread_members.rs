// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who is in a thread, and coming in and going.

use axum::http::{Method, StatusCode};
use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::json;
use slimm_discord::channel::ThreadMember;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;

use super::caller::{Ask, At, Caller, switch};
use super::threads::Thread;
use crate::discord::Discord;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::view::is_archived;
use crate::hub::Event;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::ratelimit::Class;

const PAGE_MAX: usize = 100;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/channels/{channel}/thread-members", get(list))
        .route(
            "/channels/{channel}/thread-members/@me",
            get(own).put(join).delete(leave),
        )
        .route(
            "/channels/{channel}/thread-members/{user}",
            get(one).put(add).delete(remove),
        )
}

#[derive(Deserialize)]
struct Page {
    #[serde(default, deserialize_with = "switch")]
    with_member: bool,
    after: Option<Snowflake>,
    limit: Option<usize>,
}

async fn shown(
    caller: &Caller,
    thread: &Thread,
    with_member: bool,
) -> Answer<Vec<(UserId, ThreadMember)>> {
    let people = caller.view.thread_people(&thread.channel).await?;
    let mut all = Vec::with_capacity(people.len());
    for person in people {
        let mut one = caller.view.thread_member(&thread.channel, &person).await?;
        if with_member {
            one.member = caller.view.member(person.user_id).await?;
        }
        all.push((person.user_id, one));
    }
    all.sort_by_key(|(_, one)| one.user_id);
    Ok(all)
}

/// Whole unless the members themselves are asked for, which Discord gives in pages.
async fn list(
    caller: Caller,
    At(id): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Vec<ThreadMember>>> {
    caller.charge(Class::AuthedRead)?;
    let thread = Thread::at(&caller, id).await?;
    let limit = page.limit.unwrap_or(PAGE_MAX);
    if !(1..=PAGE_MAX).contains(&limit) {
        let said = "int value should be between 1 and 100.";
        return Err(FieldErrors::one("limit", "NUMBER_TYPE_MAX", said).into());
    }
    let limit = if page.with_member { limit } else { usize::MAX };
    let all = shown(&caller, &thread, page.with_member).await?;
    let all = all.into_iter().map(|(_, one)| one);
    let all = all.filter(|one| page.after.is_none_or(|after| one.user_id > after));
    Ok(Json(all.take(limit).collect()))
}

async fn one(
    caller: Caller,
    At((id, who)): At<(Snowflake, Snowflake)>,
    Ask(page): Ask<Page>,
) -> Answer<Json<ThreadMember>> {
    find(&caller, id, who, page.with_member).await
}

async fn own(
    caller: Caller,
    At(id): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<ThreadMember>> {
    let own = caller.view.ids().user(caller.view.bot()).await?;
    find(&caller, id, own, page.with_member).await
}

async fn find(
    caller: &Caller,
    id: Snowflake,
    who: Snowflake,
    with_member: bool,
) -> Answer<Json<ThreadMember>> {
    caller.charge(Class::AuthedRead)?;
    let thread = Thread::at(caller, id).await?;
    let all = shown(caller, &thread, with_member).await?;
    let found = all.into_iter().find(|(_, one)| one.user_id == who);
    found
        .map(|(_, one)| Json(one))
        .or_unknown(error::UNKNOWN_MEMBER)
}

async fn join(caller: Caller, At(id): At<Snowflake>) -> Answer<StatusCode> {
    let own = caller.view.bot();
    enter(&caller, id, own).await
}

async fn leave(caller: Caller, At(id): At<Snowflake>) -> Answer<StatusCode> {
    let own = caller.view.bot();
    exit(&caller, id, own).await
}

async fn add(caller: Caller, At((id, who)): At<(Snowflake, Snowflake)>) -> Answer<StatusCode> {
    let who = caller.member(who).await?;
    enter(&caller, id, who).await
}

async fn remove(caller: Caller, At((id, who)): At<(Snowflake, Snowflake)>) -> Answer<StatusCode> {
    let who = caller.member(who).await?;
    exit(&caller, id, who).await
}

async fn open_thread(caller: &Caller, id: Snowflake) -> Answer<Thread> {
    let thread = Thread::at(caller, id).await?;
    match is_archived(&thread.shown) {
        true => Err(error::THREAD_ARCHIVED.into()),
        false => Ok(thread),
    }
}

/// Only who sees the channel a thread belongs to can be in it.
async fn enter(caller: &Caller, id: Snowflake, who: UserId) -> Answer<StatusCode> {
    let thread = open_thread(caller, id).await?;
    let channel = thread.channel.id;
    if !thread.is_private() {
        let path = format!("/channels/{channel}/thread-members/{who}");
        let done = caller.native.done(Method::PUT, &path, None::<&()>).await;
        done.or_unknown(error::MISSING_ACCESS)?;
        return Ok(StatusCode::NO_CONTENT);
    }
    let store = caller.view.store();
    let sees = |place| store.has_permission(who, place, Permissions::VIEW_CHANNEL);
    // Whoever sees it anyway needs no row, and one above the bot could be given none.
    if sees(channel).await? {
        caller.charge(Class::Write)?;
        return Ok(StatusCode::NO_CONTENT);
    }
    let parent = caller.view.private_parent(&thread.channel).await?;
    let parent = parent.or_unknown(error::UNKNOWN_CHANNEL)?;
    if !sees(parent).await? {
        caller.charge(Class::Write)?;
        return Err(error::MISSING_ACCESS.into());
    }
    let_in(caller, &thread, who, true).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn exit(caller: &Caller, id: Snowflake, who: UserId) -> Answer<StatusCode> {
    let thread = open_thread(caller, id).await?;
    let channel = thread.channel.id;
    if !thread.is_private() {
        let path = format!("/channels/{channel}/thread-members/{who}");
        let done = caller.native.done(Method::DELETE, &path, None::<&()>).await;
        done.or_unknown(error::UNKNOWN_MEMBER)?;
        return Ok(StatusCode::NO_CONTENT);
    }
    let people = caller.view.thread_people(&thread.channel).await?;
    if !people.iter().any(|person| person.user_id == who) {
        caller.charge(Class::Write)?;
        return Err(error::UNKNOWN_MEMBER.into());
    }
    let_in(caller, &thread, who, false).await?;
    Ok(StatusCode::NO_CONTENT)
}

/// Lets somebody into a private thread by name, or out of it. What they are denied stays.
async fn let_in(caller: &Caller, thread: &Thread, who: UserId, into: bool) -> Answer<()> {
    let channel = thread.channel.id;
    let rows = caller.view.store().channel_overwrites(channel).await?;
    let held = rows.iter().find(|row| row.target_id == who.0);
    let (allow, deny) = held.map_or((Permissions::NONE, Permissions::NONE), |row| {
        (row.allow, row.deny)
    });
    let view = Permissions::VIEW_CHANNEL;
    let (allow, deny) = match into {
        true => (allow.union(view), deny.remove(view)),
        false => (allow.remove(view), deny),
    };
    let mut row = json!({"kind": "member", "id": who.to_string(),
        "allow": allow.bits(), "deny": deny.bits()});
    if allow.union(deny) == Permissions::NONE {
        row["remove"] = json!(true);
    }
    let path = format!("/channels/{channel}/overwrites");
    let body = json!({"overwrites": [row]});
    let done = caller.native.done(Method::PUT, &path, Some(&body)).await;
    done.or_unknown(error::UNKNOWN_CHANNEL)?;
    let (added, removed) = match into {
        true => (vec![who], Vec::new()),
        false => (Vec::new(), vec![who]),
    };
    caller.discord.app.hub.publish(Event::ThreadMembersChanged {
        channel_id: channel,
        added,
        removed,
    });
    Ok(())
}
