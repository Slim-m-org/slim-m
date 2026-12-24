// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Invites: made for a channel, looked up by their code, listed and ended.
//!
//! A code is a credential here, so natively another person's is shown only to who may both
//! invite and manage roles. A bot without that is refused the lists rather than shown a part.

use axum::extract::Request;
use axum::http::Method;
use axum::routing::get;
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::json;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::invite::{DEFAULT_AGE, Invite as WireInvite, MAX_AGE, MAX_USES};

use super::caller::{Ask, At, Caller, switch};
use super::spot::Spot;
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, OrUnknown};
use crate::discord::native::dto::Invite;
use crate::discord::native::segment;
use crate::http;
use crate::ratelimit::Class;
use crate::store::now_ms;

/// The native list's own page size, and how many invites Discord lets a server have.
const PAGE: usize = 100;
const LISTED: usize = 1000;

pub(super) fn routes() -> Router<Discord> {
    Router::new()
        .route("/channels/{channel}/invites", get(of_channel).post(create))
        .route("/guilds/{guild}/invites", get(of_guild))
        .route("/invites/{code}", get(one).delete(end))
}

#[derive(Deserialize)]
#[serde(default)]
struct Wanted {
    #[serde(deserialize_with = "slimm_discord::loose::maybe_number")]
    max_age: Option<i64>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_number")]
    max_uses: Option<i64>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    unique: Option<bool>,
    role_ids: Option<Vec<Snowflake>>,
}

impl Default for Wanted {
    fn default() -> Self {
        Self {
            max_age: Some(DEFAULT_AGE),
            max_uses: None,
            unique: None,
            role_ids: None,
        }
    }
}

impl Wanted {
    fn check(&self) -> Answer<()> {
        let mut wrong = FieldErrors::default();
        for (name, value, most) in [
            ("max_age", self.max_age, MAX_AGE),
            ("max_uses", self.max_uses, MAX_USES),
        ] {
            if value.is_some_and(|value| !(0..=most).contains(&value)) {
                let said = format!("int value should be between 0 and {most}.");
                wrong.add(name, "NUMBER_TYPE_MAX", said);
            }
        }
        if self.role_ids.as_ref().is_some_and(|roles| roles.len() > 1) {
            let said = "Must be 1 or fewer in length.";
            wrong.add("role_ids", "BASE_TYPE_MAX_LENGTH", said);
        }
        Ok(wrong.done()?)
    }
}

async fn create(
    caller: Caller,
    At(channel): At<Snowflake>,
    request: Request,
) -> Answer<Json<WireInvite>> {
    let channel = match Spot::at(&caller, channel).await? {
        Spot::Channel(channel) => channel,
        _ => return Err(error::WRONG_CHANNEL_TYPE.into()),
    };
    let wanted: Wanted = read_json(request).await?;
    wanted.check()?;
    let lasts = wanted.max_age.unwrap_or(DEFAULT_AGE);
    let max_uses = wanted.max_uses.filter(|uses| *uses > 0);
    let role = match wanted.role_ids.unwrap_or_default().first() {
        Some(role) => Some(caller.role(*role).await?.id.to_string()),
        None => None,
    };
    // One that runs out or is used up is never shared: it may be about to end.
    let reuse = !wanted.unique.unwrap_or(false) && lasts == 0 && max_uses.is_none();
    let body = json!({
        "channel_id": channel.id.to_string(),
        "max_uses": max_uses,
        "expires_at": (lasts > 0).then(|| now_ms() + lasts * 1000),
        "role_grant": role,
        "reuse": reuse,
    });
    let made: Invite = caller.native.post("/invites", &body).await?;
    Ok(Json(caller.view.managed_invite(&made).await?))
}

/// Every invite that still works, the newest first.
async fn all(caller: &Caller) -> Answer<Vec<WireInvite>> {
    let bot = caller.view.bot();
    if !http::sees_every_invite(&caller.discord.app, bot).await? {
        caller.charge(Class::AuthedRead)?;
        return Err(error::MISSING_PERMISSIONS.into());
    }
    let mut native = caller.native.clone();
    let (mut found, mut after) = (Vec::new(), String::new());
    while found.len() < LISTED {
        let path = format!("/invites?limit={PAGE}{after}");
        let page: Vec<Invite> = native.get(&path).await?;
        native = caller.native.lookup();
        for invite in page.iter().filter(|invite| invite.usable) {
            found.push(caller.view.managed_invite(invite).await?);
        }
        match page.last().filter(|_| page.len() == PAGE) {
            Some(last) => after = format!("&before={}", segment(&last.code)),
            None => break,
        }
    }
    Ok(found)
}

async fn of_guild(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Vec<WireInvite>>> {
    caller.guild(id).await?;
    Ok(Json(all(&caller).await?))
}

async fn of_channel(caller: Caller, At(id): At<Snowflake>) -> Answer<Json<Vec<WireInvite>>> {
    let Spot::Channel(_) = Spot::at(&caller, id).await? else {
        return Err(error::WRONG_CHANNEL_TYPE.into());
    };
    let mut all = all(&caller).await?;
    all.retain(|invite| {
        invite
            .channel
            .as_ref()
            .is_some_and(|channel| channel.id == id)
    });
    Ok(Json(all))
}

#[derive(Deserialize)]
struct WithCounts {
    #[serde(default, deserialize_with = "switch")]
    with_counts: bool,
}

#[derive(Deserialize)]
struct Checked {
    usable: bool,
}

/// The native check decides, which tells nobody why a code does not work.
async fn one(
    caller: Caller,
    At(code): At<String>,
    Ask(asked): Ask<WithCounts>,
) -> Answer<Json<WireInvite>> {
    let path = format!("/invites/{}/check", segment(&code));
    let checked: Checked = caller.native.get(&path).await?;
    let key = http::invite_code_key(&code);
    let known = caller.view.store().invite(&key).await?;
    let known = known.filter(|_| checked.usable);
    let invite = Invite::from(known.or_unknown(error::UNKNOWN_INVITE)?);
    let mut shown = caller.view.invite(&invite).await?;
    if asked.with_counts {
        let guild = caller.view.guild_with_counts().await?;
        shown.approximate_member_count = guild.approximate_member_count;
        shown.approximate_presence_count = guild.approximate_presence_count;
    }
    Ok(Json(shown))
}

async fn end(caller: Caller, At(code): At<String>) -> Answer<Json<WireInvite>> {
    let store = caller.view.store();
    let known = store.invite(&http::invite_code_key(&code)).await?;
    let known = known.filter(|invite| invite.is_usable(now_ms()));
    let path = format!("/invites/{}", segment(&code));
    // Before anything is said of it: natively a code somebody may not end is an unknown one.
    let ended = caller.native.done(Method::DELETE, &path, None::<&()>).await;
    ended.or_unknown(error::UNKNOWN_INVITE)?;
    let invite = Invite::from(known.or_unknown(error::UNKNOWN_INVITE)?);
    Ok(Json(caller.view.invite(&invite).await?))
}
