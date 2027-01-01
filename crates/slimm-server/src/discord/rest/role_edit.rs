// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Making, changing, ordering and deleting roles.

use std::cmp::Reverse;

use axum::extract::Request;
use axum::http::{Method, StatusCode};
use axum::{Json, Router};
use serde::Deserialize;
use serde_json::{Value, json};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use slimm_discord::permissions;
use slimm_discord::role::Role as WireRole;
use uuid::Uuid;

use super::caller::{At, Caller};
use crate::arrange::Arrange as _;
use crate::discord::Discord;
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, Fault, OrUnknown};
use crate::discord::native::Refusal;
use crate::ids::RoleId;
use crate::limits::MAX_NAME_CHARS;
use crate::store::{Role, fold_role_name};

type Place = (Snowflake, Snowflake);

const MAX_COLOR: i64 = 0xFF_FF_FF;

pub(super) fn routes() -> Router<Discord> {
    use axum::routing::{patch, post};
    Router::new()
        .route("/guilds/{guild}/roles", post(create).patch(reorder))
        .route("/guilds/{guild}/roles/{role}", patch(edit).delete(delete))
}

/// Null says the same as nothing here.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Wanted {
    #[serde(deserialize_with = "slimm_discord::loose::maybe_text")]
    name: Option<String>,
    permissions: Option<Value>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_number")]
    color: Option<i64>,
    colors: Option<Colors>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    hoist: Option<bool>,
    #[serde(deserialize_with = "slimm_discord::loose::maybe_flag")]
    mentionable: Option<bool>,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Colors {
    #[serde(deserialize_with = "slimm_discord::loose::maybe_number")]
    primary_color: Option<i64>,
}

impl Wanted {
    /// The rights asked for, on top of those only this server knows.
    fn rights(&self, before: i64) -> Answer<Option<i64>> {
        let Some(said) = &self.permissions else {
            return Ok(None);
        };
        match permissions::parse(said) {
            Some(bits) => Ok(Some(permissions::to_slim(bits, before))),
            None => {
                let said = "Value is not a number of permissions.";
                Err(FieldErrors::one("permissions", "NUMBER_TYPE_COERCE", said).into())
            }
        }
    }

    /// The field a colour goes in here and what it holds. Zero is none.
    fn color(&self) -> Answer<Option<(&'static str, Value)>> {
        let newer = self.colors.as_ref().and_then(|colors| colors.primary_color);
        let (at, asked) = match newer {
            Some(_) => ("colors.primary_color", newer),
            None => ("color", self.color),
        };
        match asked {
            None => Ok(None),
            Some(0) => Ok(Some(("color", Value::Null))),
            Some(color) if (0..=MAX_COLOR).contains(&color) => {
                Ok(Some(("color_rgb", json!(color))))
            }
            Some(color) if color < 0 => {
                let said = "int value should be greater than or equal to 0.";
                Err(FieldErrors::one(at, "NUMBER_TYPE_MIN", said).into())
            }
            Some(_) => {
                let said = format!("int value should be less than or equal to {MAX_COLOR}.");
                Err(FieldErrors::one(at, "NUMBER_TYPE_MAX", said).into())
            }
        }
    }

    fn name(&self) -> Answer<Option<&str>> {
        let name = self.name.as_deref().map(str::trim);
        let name = name.filter(|name| !name.is_empty());
        if let Some(name) = name {
            let mut wrong = FieldErrors::default();
            wrong.length("name", name, 1, MAX_NAME_CHARS);
            wrong.done()?;
        }
        Ok(name)
    }
}

/// No two roles read alike here, so a name that is taken gets a number, as a second file would.
fn free_name(roles: &[Role], name: &str, own: Option<RoleId>) -> String {
    let others: Vec<String> = roles
        .iter()
        .filter(|role| Some(role.id) != own)
        .map(|role| fold_role_name(&role.name))
        .collect();
    let mut free = name.to_owned();
    let mut next = 2;
    while others.contains(&fold_role_name(&free)) {
        let ending = format!(" ({next})");
        let room = MAX_NAME_CHARS - ending.len();
        free = name.chars().take(room).chain(ending.chars()).collect();
        next += 1;
    }
    free
}

/// What no hand may touch: everyone's role, a bot's own, and the last that administers.
fn refused(refusal: Refusal) -> Fault {
    match refusal.status {
        StatusCode::CONFLICT => error::INVALID_ROLE.into(),
        StatusCode::NOT_FOUND => error::UNKNOWN_ROLE.into(),
        _ => refusal.into(),
    }
}

async fn role_now(caller: &Caller, id: RoleId) -> Answer<Json<WireRole>> {
    let view = caller.look_again();
    let role = view.store().role(id).await?;
    let role = role.or_unknown(error::UNKNOWN_ROLE)?;
    Ok(Json(view.role(&role).await?))
}

async fn create(
    caller: Caller,
    At(guild): At<Snowflake>,
    request: Request,
) -> Answer<Json<WireRole>> {
    caller.guild(guild).await?;
    let wanted: Wanted = read_json(request).await?;
    let roles = caller.view.roles().await?;
    let name = wanted.name()?.unwrap_or("new role");
    let color = wanted.color()?.filter(|(_, color)| !color.is_null());
    let id = RoleId(Uuid::now_v7());
    let body = json!({
        "id": id.to_string(),
        "name": free_name(roles, name, None),
        // Everyone's rights, which Discord would start from, are held without a role as well.
        "permissions": wanted.rights(0)?.unwrap_or(0),
        "mentionable": wanted.mentionable.unwrap_or(false),
    });
    let made = caller.native.done(Method::POST, "/roles", Some(&body));
    made.await.map_err(refused)?;
    let mut look = json!({});
    if wanted.hoist == Some(true) {
        look["hoist"] = json!(true);
    }
    if let Some((field, color)) = color {
        look[field] = color;
    }
    if look != json!({}) {
        let path = format!("/roles/{id}");
        let free = caller.native.lookup();
        let dressed = free.done(Method::PATCH, &path, Some(&look)).await;
        dressed.map_err(refused)?;
    }
    let made = role_now(&caller, id).await?;
    caller.after_its_event().await;
    Ok(made)
}

async fn edit(caller: Caller, At(place): At<Place>, request: Request) -> Answer<Json<WireRole>> {
    let (guild, role) = place;
    caller.guild(guild).await?;
    let wanted: Wanted = read_json(request).await?;
    let role = caller.role(role).await?;
    let mut change = json!({});
    if let Some(name) = wanted.name()?.filter(|name| *name != role.name) {
        change["name"] = json!(free_name(caller.view.roles().await?, name, Some(role.id)));
    }
    if let Some(rights) = wanted.rights(role.permissions.bits())? {
        change["permissions"] = json!(rights);
    }
    if let Some((field, color)) = wanted.color()? {
        change[field] = color;
    }
    for (field, value) in [("hoist", wanted.hoist), ("mentionable", wanted.mentionable)] {
        if let Some(value) = value {
            change[field] = json!(value);
        }
    }
    if change != json!({}) {
        let path = format!("/roles/{}", role.id);
        let done = caller.native.done(Method::PATCH, &path, Some(&change));
        done.await.map_err(refused)?;
    }
    role_now(&caller, role.id).await
}

async fn delete(caller: Caller, At((guild, role)): At<Place>) -> Answer<StatusCode> {
    caller.guild(guild).await?;
    let role = caller.role(role).await?;
    if role.managed_bot_id.is_some() {
        return Err(error::INVALID_ROLE.into());
    }
    let path = format!("/roles/{}", role.id);
    let done = caller.native.done(Method::DELETE, &path, None::<&()>);
    done.await.map_err(refused)?;
    caller.after_its_event().await;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(Deserialize)]
struct Move {
    id: Option<Snowflake>,
    #[serde(default, deserialize_with = "slimm_discord::loose::maybe_number")]
    position: Option<i64>,
}

/// The roles from the top down after the moves. A role that lands on another's place pushes
/// it down when it came from below, and up when it came from above.
fn order(roles: &[Role], moves: &[(RoleId, i64)]) -> Vec<RoleId> {
    let place = |role: &Role| {
        let to = moves.iter().rev().find(|(id, _)| *id == role.id);
        let to = to.map_or(role.position, |(_, to)| *to);
        (to, to.cmp(&role.position))
    };
    let mut order: Vec<&Role> = roles.iter().filter(|role| !role.is_everyone).collect();
    order.arrange_by_key(|role| Reverse(place(role)));
    order.into_iter().map(|role| role.id).collect()
}

async fn reorder(
    caller: Caller,
    At(guild): At<Snowflake>,
    request: Request,
) -> Answer<Json<Vec<WireRole>>> {
    caller.guild(guild).await?;
    let asked: Vec<Move> = read_json(request).await?;
    let mut moves = Vec::with_capacity(asked.len());
    for one in asked {
        if let (Some(id), Some(to)) = (one.id, one.position) {
            moves.push((caller.role(id).await?.id, to));
        }
    }
    let roles = caller.view.roles().await?;
    let words = |ids: Vec<RoleId>| -> Vec<String> { ids.iter().map(RoleId::to_string).collect() };
    let body = json!({
        "role_ids": words(order(roles, &moves)),
        "expected_role_ids": words(order(roles, &[])),
    });
    let done = caller
        .native
        .done(Method::PATCH, "/roles/reorder", Some(&body));
    done.await?;
    Ok(Json(caller.look_again().all_roles().await?))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permissions::Permissions;

    fn role(name: &str, position: i64) -> Role {
        Role {
            id: RoleId(Uuid::now_v7()),
            name: name.to_owned(),
            permissions: Permissions::NONE,
            is_everyone: position == 0,
            mentionable: false,
            created_at: 0,
            managed_bot_id: None,
            is_bots_role: false,
            position,
            hoist: false,
            color: None,
            color_rgb: None,
        }
    }

    fn after(moves: &[(usize, i64)]) -> String {
        let roles = [
            role("a", 4),
            role("b", 3),
            role("c", 2),
            role("d", 1),
            role("e", 0),
        ];
        let moves: Vec<_> = moves.iter().map(|(at, to)| (roles[*at].id, *to)).collect();
        let name = |id: RoleId| {
            roles
                .iter()
                .find(|role| role.id == id)
                .unwrap()
                .name
                .clone()
        };
        order(&roles, &moves).into_iter().map(name).collect()
    }

    #[test]
    fn a_role_takes_the_place_it_was_given() {
        assert_eq!(after(&[]), "abcd");
        assert_eq!(after(&[(3, 3)]), "adbc");
        assert_eq!(after(&[(0, 2)]), "bcad");
        assert_eq!(after(&[(3, 9)]), "dabc");
        assert_eq!(after(&[(0, 1), (1, 2), (2, 3), (3, 4)]), "dcba");
    }

    #[test]
    fn a_name_that_is_taken_gets_a_number() {
        let roles = [role("Muted", 2), role("muted (2)", 1)];
        assert_eq!(free_name(&roles, "Muted", None), "Muted (3)");
        assert_eq!(free_name(&roles, "Muted", Some(roles[0].id)), "Muted");
        let long = "x".repeat(MAX_NAME_CHARS);
        let named = free_name(&[role(&long, 1)], &long, None);
        assert_eq!(named.chars().count(), MAX_NAME_CHARS);
    }
}
