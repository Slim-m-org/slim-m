// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one place that decides what a new account may not do yet. Every route that shows
//! words or files to others, or reaches a stranger, asks [`ask`]; `it_infra::new_account_gate`
//! lists them and fails on a route nobody has classified.

use std::collections::BTreeSet;

use axum::routing::get;
use axum::{Router, extract::Path, extract::State, http::StatusCode};
use serde::Serialize;
use serde_json::Value;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, WRITE};
use super::joining::profile_changed;
use super::messages::parse_uuid;
use super::participant::Participant;
use super::surface_state::with_held_state;
use crate::code_fences::prose_with_every_link;
use crate::hidden_chars::strip_reading_rewrites;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::push::recipients::{directly_named, mention_kinds, role_names_said};
use crate::store::ForwardSource;

/// How many different people or roles one message may name while limited.
const MOST_NAMES: usize = 8;

/// What somebody is about to do.
pub(crate) enum Act<'a> {
    /// A message or comment: no links outside code, no mass mentions, only a few names.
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
    Names,
    File,
    Webhook,
    Stranger,
}

impl Refused {
    pub(crate) fn sentence(self) -> &'static str {
        match self {
            Refused::Link => "new accounts can't post links yet",
            Refused::Mass => "new accounts can't mention everyone yet",
            Refused::Names => "new accounts can't mention more than 8 names at once yet",
            Refused::File => "new accounts can't send files or pictures yet",
            Refused::Webhook => "new accounts can't add webhooks yet",
            Refused::Stranger => {
                "New accounts can't start private messages yet. They can write to you first, \
                 or you can write to a moderator."
            }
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
    let said = refused.sentence();
    let said = match refused {
        Refused::Stranger => said.to_owned(),
        _ => format!("{said}, you can in {}", wait_words(seconds_left)),
    };
    ApiError::NewAccount(said, seconds_left)
}

/// What the `has:link` search filter calls a link.
pub(crate) fn has_link(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    lower.contains("http://") || lower.contains("https://")
}

/// What a message's words would be refused for, and into `crowd_roles` the roles a mass mention names.
fn refused_words(texts: &[&str], crowd_roles: &mut Vec<String>) -> Option<Refused> {
    let mut names = BTreeSet::new();
    let (mut mass, mut everyone) = (false, false);
    for text in texts {
        let text = strip_reading_rewrites(text);
        if has_link(&prose_with_every_link(&text)) {
            return Some(Refused::Link);
        }
        mass |= mention_kinds(&text).mass_or_role;
        let (all, roles) = role_names_said(&text);
        everyone |= all;
        names.extend(directly_named(&text));
        names.extend(roles.iter().cloned());
        crowd_roles.extend(roles);
    }
    if names.len() > MOST_NAMES {
        crowd_roles.clear();
        return Some(Refused::Names);
    }
    if everyone {
        crowd_roles.clear();
    }
    mass.then_some(Refused::Mass)
}

/// Passes, or refuses with how long is left. Reads nothing when `act` is never limited.
pub(crate) async fn ask(state: &AppState, user_id: UserId, act: Act<'_>) -> Result<(), ApiError> {
    let mut crowd_roles = Vec::new();
    let refused = match act {
        Act::Say(texts) => refused_words(texts, &mut crowd_roles),
        Act::Show(texts) => texts
            .iter()
            .any(|t| has_link(&strip_reading_rewrites(t)))
            .then_some(Refused::Link),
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
        Some(source) => {
            let words = prose_with_every_link(&strip_reading_rewrites(&source.origin.content));
            ask(state, user_id, Act::Show(&[&words])).await
        }
        None => Ok(()),
    }
}

/// [`ask`] for what somebody gives a module, which may post it as theirs: held like a message.
pub(crate) async fn ask_to_type(
    state: &AppState,
    user_id: UserId,
    input: &str,
) -> Result<(), ApiError> {
    let read = with_escapes_read(input).replace("\\/", "/");
    let mut words = Vec::new();
    match serde_json::from_str(input) {
        Ok(json) => words_in(json, &mut words),
        // Not JSON, but the module may know another format with the same escapes.
        Err(_) => words.extend([input.to_owned(), read.clone()]),
    }
    let mut shown: Vec<&str> = words.iter().map(String::as_str).collect();
    ask(state, user_id, Act::Say(&shown)).await?;
    // A link in code as well: a module need not keep the code marks.
    shown.push(&read);
    ask(state, user_id, Act::Show(&shown)).await
}

/// [`ask_to_type`] for a press on a shared frame. The `state` it may carry gives way to the
/// host's own, so it is not the presser's words.
pub(crate) async fn ask_to_press(
    state: &AppState,
    user_id: UserId,
    input: &str,
) -> Result<(), ApiError> {
    ask_to_type(state, user_id, &with_held_state(input, None)).await
}

/// `text` with each `\uXXXX` in it as the character it stands for.
fn with_escapes_read(text: &str) -> String {
    let mut read = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(at) = rest.find("\\u") {
        read.push_str(&rest[..at]);
        rest = &rest[at + 2..];
        let code = rest.get(..4).map(|hex| u32::from_str_radix(hex, 16));
        match code.and_then(Result::ok).and_then(char::from_u32) {
            Some(letter) => {
                read.push(letter);
                rest = &rest[4..];
            }
            None => read.push_str("\\u"),
        }
    }
    read + rest
}

/// Every text in `json`, unescaped as the module reads it.
fn words_in(json: Value, words: &mut Vec<String>) {
    match json {
        Value::String(text) => words.push(text),
        Value::Array(items) => items.into_iter().for_each(|item| words_in(item, words)),
        Value::Object(fields) => {
            for (name, value) in fields {
                words.push(name);
                words_in(value, words);
            }
        }
        Value::Null | Value::Bool(_) | Value::Number(_) => {}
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
        profile_changed(&state, target).await;
    }
    Ok(StatusCode::NO_CONTENT)
}
