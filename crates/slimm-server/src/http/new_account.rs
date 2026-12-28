// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one place that decides what a new account may not do yet. Every route that shows
//! words or files to others, or reaches a stranger, asks [`ask`]; `it_infra::new_account_gate`
//! lists them and fails on a route nobody has classified.

use axum::routing::get;
use axum::{Router, extract::Path, extract::State, http::StatusCode};
use serde::Serialize;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE};
use super::messages::parse_uuid;
use super::participant::Participant;
use crate::hub::Event;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::push::recipients::{mention_kinds, role_names_said};
use crate::store::ForwardSource;

/// What somebody is about to do.
pub(crate) enum Act<'a> {
    /// A message or comment: neither links nor mass mentions.
    Say(&'a [&'a str]),
    /// A name, title or profile line: no links.
    Show(&'a [&'a str]),
    /// Uploading a file or showing one.
    Attach,
    Webhook,
    /// Starting or widening a private conversation.
    Reach(&'a [UserId]),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Refused {
    Link,
    Mass,
    File,
    Webhook,
    Stranger,
}

impl Refused {
    pub(crate) fn sentence(self) -> &'static str {
        match self {
            Refused::Link => "new accounts can't post links yet",
            Refused::Mass => "new accounts can't mention everyone yet",
            Refused::File => "new accounts can't send files or pictures yet",
            Refused::Webhook => "new accounts can't add webhooks yet",
            Refused::Stranger => "new accounts can't message people they haven't talked with yet",
        }
    }
}

/// "5 minutes", "3 hours" or "2 days", rounded up so it never promises too early.
fn wait_words(seconds: i64) -> String {
    let (size, unit) = match seconds {
        ..3_600 => (60, "minute"),
        3_600..172_800 => (3_600, "hour"),
        _ => (86_400, "day"),
    };
    let count = (seconds.max(1) + size - 1) / size;
    let plural = if count == 1 { "" } else { "s" };
    format!("{count} {unit}{plural}")
}

/// Answered as a 400 and not a 403: an older app shows a 400's sentence and hides a 403's.
fn refusal(refused: Refused, seconds_left: i64) -> ApiError {
    let wait = wait_words(seconds_left);
    ApiError::NewAccount(
        format!("{}, you can in {wait}", refused.sentence()),
        seconds_left,
    )
}

/// The server's own idea of a link, the same as the `has:link` search filter.
pub(crate) fn has_link(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    lower.contains("http://") || lower.contains("https://")
}

/// Passes, or refuses with how long is left. Reads nothing when `act` is never limited.
pub(crate) async fn ask(state: &AppState, user_id: UserId, act: Act<'_>) -> Result<(), ApiError> {
    let mut crowd_roles = Vec::new();
    let refused = match act {
        Act::Say(texts) | Act::Show(texts) if texts.iter().any(|t| has_link(t)) => {
            Some(Refused::Link)
        }
        Act::Say(texts) => {
            let mass = texts.iter().any(|t| mention_kinds(t).mass_or_role);
            if !mass {
                return Ok(());
            }
            for text in texts {
                let (everyone, roles) = role_names_said(text);
                if everyone {
                    crowd_roles.clear();
                    break;
                }
                crowd_roles.extend(roles);
            }
            Some(Refused::Mass)
        }
        Act::Show(_) => None,
        Act::Attach => Some(Refused::File),
        Act::Webhook => Some(Refused::Webhook),
        Act::Reach(_) => Some(Refused::Stranger),
    };
    let Some(refused) = refused else {
        return Ok(());
    };
    let Some(seconds_left) = state.store.new_account_seconds_left(user_id).await? else {
        return Ok(());
    };
    // Naming only moderators, or nobody who would be pinged, is not a mass mention.
    if refused == Refused::Mass
        && !crowd_roles.is_empty()
        && !state.store.pings_a_crowd(&crowd_roles).await?
    {
        return Ok(());
    }
    if let Act::Reach(others) = act
        && !reaches_a_stranger(state, user_id, others).await?
    {
        return Ok(());
    }
    Err(refusal(refused, seconds_left))
}

async fn reaches_a_stranger(
    state: &AppState,
    user_id: UserId,
    others: &[UserId],
) -> Result<bool, ApiError> {
    for &other in others {
        if other == user_id
            || state.store.shares_conversation(user_id, other).await?
            || state.store.is_bot(other).await?
            || state.store.is_moderator(other).await?
        {
            continue;
        }
        return Ok(true);
    }
    Ok(false)
}

/// [`ask`] for one message: its words, its files, and the words it forwards.
pub(crate) async fn ask_to_send(
    state: &AppState,
    user_id: UserId,
    content: &str,
    files: bool,
    forward: Option<&ForwardSource>,
) -> Result<(), ApiError> {
    ask(state, user_id, Act::Say(&[content])).await?;
    if files {
        ask(state, user_id, Act::Attach).await?;
    }
    match forward {
        Some(source) => ask(state, user_id, Act::Show(&[&source.origin.content])).await,
        None => Ok(()),
    }
}

/// Refuses a link in the name an account is about to be made with, where new accounts are limited.
pub(crate) async fn ask_at_signup(state: &AppState, name: &str) -> Result<(), ApiError> {
    if !has_link(name) || !state.store.is_bootstrapped().await? {
        return Ok(());
    }
    match state.store.new_account_limit_seconds().await? {
        0 => Ok(()),
        seconds_left => Err(refusal(Refused::Link, seconds_left)),
    }
}

pub fn routes() -> Router<AppState> {
    Router::new().route("/members/{user_id}/new-account", get(read).delete(free))
}

#[derive(Serialize)]
struct NewAccountDto {
    /// Seconds the account is still limited, or null when it is not.
    seconds_left: Option<i64>,
}

async fn require_moderator(state: &AppState, caller: UserId) -> Result<(), ApiError> {
    let held = state.store.base_permissions(caller).await?;
    match held.contains(Permissions::KICK_MEMBERS) {
        true => Ok(()),
        false => Err(ApiError::Lacks(Permissions::KICK_MEMBERS)),
    }
}

async fn read(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<Json<NewAccountDto>, ApiError> {
    let target = UserId(parse_uuid(&user_id)?);
    require_moderator(&state, ctx.user_id).await?;
    let seconds_left = state.store.new_account_seconds_left(target).await?;
    Ok(Json(NewAccountDto { seconds_left }))
}

/// Lifts the limits from one member. Idempotent.
async fn free(
    Participant(ctx): Participant<WRITE>,
    Path(user_id): Path<String>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    let target = UserId(parse_uuid(&user_id)?);
    require_moderator(&state, ctx.user_id).await?;
    if state.store.free_new_account(target).await? {
        state.hub.publish(Event::ProfileChanged(target));
    }
    Ok(StatusCode::NO_CONTENT)
}
