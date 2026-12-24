// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Starting a private thread: see `crate::store::private_threads` for who sees one.

use std::sync::Arc;

use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::middleware::from_fn;
use axum::routing::post;
use serde::Deserialize;

use super::AppState;
use super::channels::channel_dto::ChannelDto;
use super::channels::channel_slow_mode::validate_slow_mode_seconds;
use super::channels::channel_validation::validate_channel_name;
use super::error::ApiError;
use super::extract::{Json, WRITE, enforce};
use super::messages::parse_uuid;
use super::participant::Participant;
use super::post_commit::run_to_completion;
use super::space_owner::turn_to_judge;
use crate::hub::Event;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{NewPrivateThread, PrivateThreadError, Whose};

const BODY_LIMIT: usize = 4 * 1024;

/// What starting one takes in the channel it is for. This is the one place that says so; the
/// `CREATE_PRIVATE_THREADS` a bot is shown is held to it by a test below. Bots get by with less,
/// because the app has no place for these threads yet: docs/discord-compat/design.md, "Private
/// threads".
const fn needed(by_a_bot: bool) -> Permissions {
    let writes = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    let manages = Permissions::MANAGE_CHANNELS.union(Permissions::MANAGE_ROLES);
    match by_a_bot {
        true => writes,
        false => writes.union(manages),
    }
}

pub fn routes() -> Router<AppState> {
    Router::new()
        .route(
            "/channels/{channel_id}/private-threads",
            post(start).layer(from_fn(run_to_completion)),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Deserialize)]
struct StartRequest {
    /// A UUIDv7 of the caller's, so asking again makes no second one.
    id: String,
    name: String,
    #[serde(default)]
    slow_mode_seconds: i64,
    #[serde(default = "yes")]
    invitable: bool,
}

fn yes() -> bool {
    true
}

/// The caller is its first member and brings in the others, who have to see the channel too.
async fn start(
    Participant(ctx): Participant<WRITE>,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<StartRequest>,
) -> Result<Json<ChannelDto>, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::PrivateThread)?;
    let under = ChannelId(parse_uuid(&channel_id)?);
    may_start(&state, ctx.user_id, under).await?;
    let new = NewPrivateThread {
        id: ChannelId(parse_uuid(&req.id)?),
        under,
        name: validate_channel_name(&req.name)?,
        slow_mode_seconds: validate_slow_mode_seconds(req.slow_mode_seconds)?,
        by: ctx.user_id,
        invitable: req.invitable,
    };
    let in_order = state.hub.channel_news().await;
    let (judge, turn) = turn_to_judge(&state).await?;
    may_start(&judge, ctx.user_id, under).await?;
    let made = match judge.store.start_private_thread(turn, new).await {
        Ok(made) => made,
        Err(PrivateThreadError::NoPlace) => {
            return Err(ApiError::BadRequest(
                "a private thread belongs to a text channel, not to a thread",
            ));
        }
        Err(PrivateThreadError::TooMany(whose)) => {
            return Err(too_many(whose));
        }
        Err(PrivateThreadError::Channel(err)) => return Err(err.into()),
    };
    if made.fresh {
        let channel = Arc::new(made.channel.clone());
        state.hub.publish(Event::ChannelCreated(channel, true));
    }
    drop(in_order);
    let reader = (ctx.user_id, made.channel.id);
    if !made.fresh && !holds(&state, reader.0, reader.1, Permissions::VIEW_CHANNEL).await? {
        // Taken out of it since, so what it is called now is no longer theirs to read.
        return Err(ApiError::Forbidden);
    }
    Ok(Json(ChannelDto::with_restricted(made.channel, true)))
}

async fn may_start(state: &AppState, caller: UserId, under: ChannelId) -> Result<(), ApiError> {
    let held = state.store.permissions_in_channel(caller, under).await?;
    match held.contains(needed(state.store.is_bot(caller).await?)) {
        true => Ok(()),
        false => Err(ApiError::Forbidden),
    }
}

/// Beside the refusal of one more open thread, and of one more at all.
pub(crate) const TOO_MANY_OPEN: &str = "too_many_open_private_threads";
pub(crate) const TOO_MANY: &str = "too_many_private_threads";

pub(super) fn too_many(whose: Whose) -> ApiError {
    let (code, message) = match whose {
        Whose::Channel => (
            TOO_MANY_OPEN,
            "the channel has too many open private threads",
        ),
        Whose::Maker => (
            TOO_MANY_OPEN,
            "whoever started it has too many open private threads",
        ),
        Whose::Server => (
            TOO_MANY_OPEN,
            "the server has too many open private threads",
        ),
        Whose::MakerAll => (
            TOO_MANY,
            "whoever started it has too many private threads, closed ones included; delete some",
        ),
        Whose::All => (
            TOO_MANY,
            "the server has too many private threads, closed ones included; delete some",
        ),
    };
    ApiError::Coded {
        status: StatusCode::CONFLICT,
        message,
        code,
    }
}

/// What naming one takes, for a change that comes through no route.
pub(crate) fn may_be_called(name: &str) -> bool {
    validate_channel_name(name).is_ok()
}

async fn holds(
    state: &AppState,
    user: UserId,
    thread: ChannelId,
    rights: Permissions,
) -> Result<bool, ApiError> {
    let held = state.store.permissions_in_channel(user, thread).await?;
    Ok(held.contains(rights))
}

/// Whether `user` started this private thread and still writes in it. They may name it and delete
/// it, and have no other right there for having started it.
pub(super) async fn made_private_thread(
    state: &AppState,
    user: UserId,
    channel: ChannelId,
) -> Result<bool, ApiError> {
    let thread = state.store.private_thread(channel).await?;
    let is_own = thread.is_some_and(|thread| thread.made_by == Some(user));
    let writes = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    Ok(is_own && holds(state, user, channel, writes).await?)
}

#[cfg(test)]
mod tests {
    use slimm_discord::permissions::{resolved, to_discord};

    use super::*;

    const CREATE_PRIVATE_THREADS: u64 = 1 << 36;

    #[test]
    fn a_bot_is_shown_the_right_to_start_one_exactly_when_it_has_it() {
        let writes = needed(true).bits();
        assert_ne!(to_discord(writes) & CREATE_PRIVATE_THREADS, 0);
        assert_ne!(resolved(writes) & CREATE_PRIVATE_THREADS, 0);
        // Not seeing a channel at all is said by its own bit there.
        let but_sending = !Permissions::SEND_MESSAGES.bits() & !Permissions::ADMINISTRATOR.bits();
        assert_eq!(to_discord(but_sending) & CREATE_PRIVATE_THREADS, 0);
    }
}
