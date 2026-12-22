// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Giving roles and taking them away.

use axum::Router;
use axum::http::{Method, StatusCode};
use axum::routing::put;
use slimm_discord::error;
use slimm_discord::ids::Snowflake;

use super::caller::{At, Caller};
use crate::discord::Discord;
use crate::discord::fault::{Answer, Fault};
use crate::discord::native::Refusal;
use crate::ids::{RoleId, UserId};
use crate::store::Role;

type Place = (Snowflake, Snowflake, Snowflake);

pub(super) fn routes() -> Router<Discord> {
    Router::new().route(
        "/guilds/{guild}/members/{user}/roles/{role}",
        put(give).delete(take),
    )
}

async fn give(caller: Caller, At(place): At<Place>) -> Answer<StatusCode> {
    one(&caller, place, Method::PUT).await
}

async fn take(caller: Caller, At(place): At<Place>) -> Answer<StatusCode> {
    one(&caller, place, Method::DELETE).await
}

async fn one(caller: &Caller, (guild, user, role): Place, method: Method) -> Answer<StatusCode> {
    caller.guild(guild).await?;
    let user = caller.member(user).await?;
    let role = caller.role(role).await?;
    set(caller, user, role.id, method).await?;
    Ok(StatusCode::NO_CONTENT)
}

async fn set(caller: &Caller, user: UserId, role: RoleId, method: Method) -> Answer<()> {
    let path = format!("/members/{user}/roles/{role}");
    let done = caller.native.done(method, &path, None::<&()>).await;
    done.map_err(refused)
}

/// Discord has one answer for every role that no hand may give: its own, or everyone's.
fn refused(refusal: Refusal) -> Fault {
    match refusal.status {
        StatusCode::CONFLICT | StatusCode::BAD_REQUEST => error::INVALID_ROLE.into(),
        StatusCode::NOT_FOUND => error::UNKNOWN_ROLE.into(),
        _ => refusal.into(),
    }
}

/// Follows its bot, so a list of roles says nothing about it.
fn is_managed(role: &Role) -> bool {
    role.managed_bot_id.is_some() || role.is_bots_role || role.is_everyone
}

/// Gives and takes whatever makes `wanted` the member's roles. New ones come first,
/// so that a member with one role swapped for another is at no time without either.
pub(super) async fn replace(caller: &Caller, user: UserId, wanted: &[Snowflake]) -> Answer<()> {
    let held = caller.view.store().roles_for_users(&[user]).await?;
    let held = held.into_iter().flat_map(|(_, roles)| roles);
    let held: Vec<RoleId> = held.map(|role| role.id).collect();
    let mut roles = Vec::with_capacity(wanted.len());
    for id in wanted {
        roles.push(caller.role(*id).await?);
    }
    for role in &roles {
        if !held.contains(&role.id) && !role.is_everyone {
            set(caller, user, role.id, Method::PUT).await?;
        }
    }
    for role in caller.view.roles().await? {
        let kept = roles.iter().any(|one| one.id == role.id);
        if held.contains(&role.id) && !kept && !is_managed(role) {
            set(caller, user, role.id, Method::DELETE).await?;
        }
    }
    Ok(())
}
