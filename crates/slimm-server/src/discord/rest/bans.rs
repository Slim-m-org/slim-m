// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Kicks and bans. A ban is a standing removal; a kick is one that the next sign-in ends.

use axum::body::Body;
use axum::extract::Request;
use axum::http::header::CONTENT_TYPE;
use axum::http::{Method, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::user::User;
use uuid::Uuid;

use super::caller::{Ask, At, Caller};
use crate::arrange::Arrange as _;
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::{Native, Refusal};
use crate::http::AtOnce;
use crate::ids::UserId;
use crate::ratelimit::Class;

const PAGE_MAX: usize = 1000;
const WEEK: i64 = 7 * 24 * 60 * 60;
/// How many one bulk ban may name, and how many of them the native route takes at once.
const BULK_MAX: usize = 200;
const NATIVE_BULK: usize = 64;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/guilds/{guild}/bans", get(list))
        .route(
            "/guilds/{guild}/bans/{user}",
            get(one).put(ban).delete(unban),
        )
        .route("/guilds/{guild}/bulk-ban", post(ban_many))
}

/// One line of the native list of removals.
#[derive(Deserialize)]
struct Removed {
    user_id: Uuid,
    reason: Option<String>,
    may_return: bool,
}

/// Everybody banned, with their numbers, lowest first.
async fn banned(caller: &Caller) -> Answer<Vec<(Snowflake, Removed)>> {
    let all: Vec<Removed> = caller.native.get("/members/removed").await?;
    let mut bans = Vec::with_capacity(all.len());
    for removed in all.into_iter().filter(|removed| !removed.may_return) {
        let id = caller.view.ids().user(UserId(removed.user_id)).await?;
        bans.push((id, removed));
    }
    bans.arrange_by_key(|(id, _)| *id);
    Ok(bans)
}

#[derive(serde::Serialize)]
struct Ban {
    user: User,
    reason: Option<String>,
}

async fn shown(caller: &Caller, removed: Removed) -> Answer<Ban> {
    Ok(Ban {
        user: caller.view.user_or_gone(UserId(removed.user_id)).await?,
        reason: removed.reason,
    })
}

#[derive(Deserialize)]
struct Page {
    limit: Option<usize>,
    before: Option<Snowflake>,
    after: Option<Snowflake>,
}

async fn list(
    caller: Caller,
    At(guild): At<Snowflake>,
    Ask(page): Ask<Page>,
) -> Answer<Json<Vec<Ban>>> {
    caller.guild(guild).await?;
    let limit = page.limit.unwrap_or(PAGE_MAX);
    if !(1..=PAGE_MAX).contains(&limit) {
        let said = "int value should be between 1 and 1000.";
        return Err(FieldErrors::one("limit", "NUMBER_TYPE_MAX", said).into());
    }
    let mut bans = banned(&caller).await?;
    bans.retain(|(id, _)| {
        page.before.is_none_or(|before| *id < before) && page.after.is_none_or(|after| *id > after)
    });
    if page.before.is_some() {
        // The page just before that number, still lowest first.
        bans.drain(..bans.len().saturating_sub(limit));
    }
    bans.truncate(limit);
    let people = bans.iter().map(|(_, removed)| removed.user_id);
    caller.view.meet(people).await?;
    let mut page = Vec::with_capacity(bans.len());
    for (_, removed) in bans {
        page.push(shown(&caller, removed).await?);
    }
    Ok(Json(page))
}

async fn one(caller: Caller, At((guild, user)): At<(Snowflake, Snowflake)>) -> Answer<Json<Ban>> {
    caller.guild(guild).await?;
    let bans = banned(&caller).await?;
    let found = bans.into_iter().find(|(id, _)| *id == user);
    let (_, removed) = found.or_unknown(error::UNKNOWN_BAN)?;
    Ok(Json(shown(&caller, removed).await?))
}

/// How far back a ban takes messages along; older libraries count in days.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Reach {
    #[serde(deserialize_with = "slimm_discord::loose::maybe_number")]
    delete_message_seconds: Option<i64>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_number")]
    delete_message_days: Option<i64>,
}

impl Reach {
    fn seconds(&self) -> Answer<i64> {
        let days = self
            .delete_message_days
            .map(|days| days.saturating_mul(86_400));
        match self.delete_message_seconds.or(days).unwrap_or(0) {
            seconds @ 0..=WEEK => Ok(seconds),
            _ => {
                let said = "int value should be between 0 and 604800.";
                Err(FieldErrors::one("delete_message_seconds", "NUMBER_TYPE_MAX", said).into())
            }
        }
    }
}

/// An account of this server that is no webhook's; it need not be a member any more.
async fn account(caller: &Caller, id: Snowflake) -> Answer<UserId> {
    let found = caller.view.ids().find_user(id).await?;
    let known = match found {
        Some(user) => caller.view.person(user).await?.filter(|p| !p.is_webhook),
        None => None,
    };
    match known {
        Some(person) => Ok(UserId(person.id)),
        None => {
            caller.charge(Class::AuthedRead)?;
            Err(error::UNKNOWN_USER.into())
        }
    }
}

/// The last administrator is out of everybody's reach, as an owner is on Discord.
pub(super) fn refused(refusal: Refusal) -> Fault {
    match refusal.status {
        StatusCode::CONFLICT => error::MISSING_PERMISSIONS.into(),
        StatusCode::NOT_FOUND => error::UNKNOWN_MEMBER.into(),
        _ => refusal.into(),
    }
}

async fn ban(
    caller: Caller,
    At((guild, user)): At<(Snowflake, Snowflake)>,
    request: Request,
) -> Answer<StatusCode> {
    caller.guild(guild).await?;
    let reach: Reach = read_json(request).await?;
    let user = account(&caller, user).await?;
    caller.not_itself(user)?;
    let body = json!({
        "reason": caller.reason,
        "delete_messages_seconds": reach.seconds()?,
    });
    let path = format!("/members/{user}/removal");
    let done = caller.native.done(Method::PUT, &path, Some(&body)).await;
    done.map_err(refused)?;
    Ok(StatusCode::NO_CONTENT)
}

async fn unban(
    caller: Caller,
    At((guild, user)): At<(Snowflake, Snowflake)>,
) -> Answer<StatusCode> {
    caller.guild(guild).await?;
    let lookup = caller.native.lookup();
    let all: Vec<Removed> = lookup.get("/members/removed").await?;
    let found = caller.view.ids().find_user(user).await?;
    let standing = all
        .iter()
        .any(|one| Some(UserId(one.user_id)) == found && !one.may_return);
    let Some(user) = found.filter(|_| standing) else {
        caller.charge(Class::AuthedRead)?;
        return Err(error::UNKNOWN_BAN.into());
    };
    let path = format!("/members/{user}/removal");
    caller
        .native
        .done(Method::DELETE, &path, None::<&()>)
        .await?;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Many {
    user_ids: Vec<Snowflake>,
    #[serde(flatten)]
    reach: Reach,
}

/// Bans whom it can and says who that was.
async fn ban_many(
    caller: Caller,
    At(guild): At<Snowflake>,
    request: Request,
) -> Answer<Json<Value>> {
    caller.guild(guild).await?;
    let many: Many = read_json(request).await?;
    if many.user_ids.is_empty() || many.user_ids.len() > BULK_MAX {
        let said = format!("Must be between 1 and {BULK_MAX} in length.");
        return Err(FieldErrors::one("user_ids", "BASE_TYPE_BAD_LENGTH", said).into());
    }
    let how = json!({
        "reason": caller.reason,
        "delete_messages_seconds": many.reach.seconds()?,
    });
    let (mut done, mut failed, mut known) = (Vec::new(), Vec::new(), Vec::new());
    for id in many.user_ids {
        match caller.view.ids().find_user(id).await? {
            Some(user) if user != caller.view.bot() => known.push((id, user)),
            _ => failed.push(id),
        }
    }
    if known.is_empty() {
        caller.charge(Class::Write)?;
    }
    for some in known.chunks(NATIVE_BULK) {
        let users: Vec<UserId> = some.iter().map(|(_, user)| *user).collect();
        for ((id, _), out) in some.iter().zip(remove(&caller.native, &users, &how).await?) {
            if out { &mut done } else { &mut failed }.push(*id);
        }
    }
    match done.is_empty() {
        true => Err(error::BULK_BAN_FAILED.into()),
        false => Ok(Json(json!({"banned_users": done, "failed_users": failed}))),
    }
}

/// Puts out as many of these as may be, for the price of one act; says for each whether it worked.
pub(super) async fn remove(native: &Native, users: &[UserId], how: &Value) -> Answer<Vec<bool>> {
    let mut all = how.clone();
    let ids: Vec<String> = users.iter().map(UserId::to_string).collect();
    all["user_ids"] = json!(ids);
    // All of them or none, so one out of reach sends the rest the long way round.
    let together = native.done(Method::POST, "/members/bulk-removal", Some(&all));
    match together.await {
        Ok(()) => return Ok(vec![true; users.len()]),
        Err(refused) if refused.status == StatusCode::TOO_MANY_REQUESTS => {
            return Err(refused.into());
        }
        Err(refused) if refused.status.is_server_error() => return Err(refused.into()),
        Err(_) => {}
    }
    let free = native.lookup();
    // One ceiling for what goes of all their messages, as in the request for all of them.
    let at_once = AtOnce::default();
    let how = how.to_string();
    let mut out = Vec::with_capacity(users.len());
    for user in users {
        let request = Request::put(format!("/members/{user}/removal"))
            .header(CONTENT_TYPE, "application/json")
            .extension(at_once.clone())
            .body(Body::from(how.clone()));
        let request = request.map_err(|error| Fault::Broken(error.into()))?;
        match free.raw(request).await {
            // Asked again, those who are out already are no error.
            Err(refused) if refused.status == StatusCode::TOO_MANY_REQUESTS => {
                return Err(refused.into());
            }
            done => out.push(done.is_ok()),
        }
    }
    Ok(out)
}
