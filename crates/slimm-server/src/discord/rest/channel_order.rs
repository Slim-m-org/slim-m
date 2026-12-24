// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moving channels and categories. Only the moves are handed on: the store works the whole order out
//! from them as it writes, so moves made at the same time do not undo each other.

use std::collections::HashSet;

use axum::Router;
use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::routing::patch;
use serde::Deserialize;
use serde_json::json;
use slimm_discord::error;
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller, present};
use super::channel_edit::manages_channels;
use super::spot::Spot;
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, OrUnknown};
use crate::http::in_process::Moving;
use crate::ids::{ChannelCategoryId, ChannelId};
use crate::ratelimit::Class;
pub(super) use crate::store::Move;
use crate::store::Moves;

pub(super) fn routes() -> Router<Discord> {
    Router::new().route("/guilds/{guild}/channels", patch(reorder))
}

/// Discord has no more channels in a server than half of this.
const MOVES_MAX: usize = 1000;

/// Moves channels, which the caller has paid for.
pub(super) async fn move_channels(caller: &Caller, moves: Moves<ChannelId>) -> Answer<()> {
    if moves.is_empty() {
        return Ok(());
    }
    let free = caller.native.lookup();
    let synced = moves.iter().filter(|(_, to)| to.sync).map(|(id, _)| *id);
    let synced: Vec<ChannelId> = synced.collect();
    let moving = free.moving(Moving::Channels(moves));
    let body = json!({});
    let done = moving.done(Method::PUT, "/channels/order", Some(&body));
    done.await?;
    for id in synced {
        let address = format!("/channels/{id}/overwrites/sync");
        let done = free.done(Method::POST, &address, None::<&()>).await;
        done.or_unknown(error::UNKNOWN_CHANNEL)?;
    }
    Ok(())
}

/// Moves categories, which the caller has paid for, among those beside them; on Discord none
/// holds another.
pub(super) async fn move_categories(
    caller: &Caller,
    moves: Moves<ChannelCategoryId>,
) -> Answer<()> {
    if moves.is_empty() {
        return Ok(());
    }
    let moving = caller.native.lookup().moving(Moving::Categories(moves));
    let body = json!({"groups": []});
    let done = moving.done(Method::PUT, "/categories/order", Some(&body));
    Ok(done.await?)
}

/// The category a channel shall go into.
pub(super) async fn category(
    caller: &Caller,
    id: Option<Snowflake>,
) -> Answer<Option<ChannelCategoryId>> {
    let Some(id) = id else { return Ok(None) };
    match caller.view.category_at(id).await? {
        Some(category) => Ok(Some(category.id)),
        None => {
            let said = "Not a category of this server.";
            let wrong = error::FieldErrors::one("parent_id", "CHANNEL_PARENT_INVALID", said);
            Err(wrong.into())
        }
    }
}

#[derive(Deserialize)]
struct Asked {
    id: Snowflake,
    #[serde(default, deserialize_with = "slimm_discord::loose::maybe_number")]
    position: Option<i64>,
    #[serde(default, deserialize_with = "slimm_discord::loose::maybe_flag")]
    lock_permissions: Option<bool>,
    #[serde(default, deserialize_with = "present")]
    parent_id: Option<Option<Snowflake>>,
}

async fn reorder(caller: Caller, At(guild): At<Snowflake>, request: Request) -> Answer<StatusCode> {
    caller.charge(Class::Write)?;
    caller.guild(guild).await?;
    manages_channels(&caller).await?;
    let asked: Vec<Asked> = read_json(request).await?;
    let named: HashSet<Snowflake> = asked.iter().map(|one| one.id).collect();
    if asked.len() > MOVES_MAX || named.len() < asked.len() {
        let said = format!("Must name at most {MOVES_MAX} channels, each of them once.");
        return Err(error::FieldErrors::one("", "BASE_TYPE_BAD_VALUE", said).into());
    }
    let (mut channels, mut categories) = (Moves::new(), Moves::new());
    for one in asked {
        let mut to = Move {
            position: one.position,
            sync: one.lock_permissions == Some(true),
            ..Move::default()
        };
        match Spot::at(&caller, one.id).await? {
            Spot::Category(category) => {
                categories.insert(category.id, to);
            }
            Spot::Channel(channel) => {
                if let Some(parent) = one.parent_id {
                    to.parent = Some(category(&caller, parent).await?);
                }
                channels.insert(channel.id, to);
            }
            Spot::Thread(_) | Spot::Private(_) => return Err(error::WRONG_CHANNEL_TYPE.into()),
        }
    }
    move_categories(&caller, categories).await?;
    move_channels(&caller, channels).await?;
    Ok(StatusCode::NO_CONTENT)
}
