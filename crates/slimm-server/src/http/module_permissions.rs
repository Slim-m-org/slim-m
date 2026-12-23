// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The dynamic half of the roles surface: module-declared permissions,
//! registered by `http::dock`'s install handler, appear here as grantable
//! rows alongside `http::roles`'s core bitmask, and a role's grant of one
//! round-trips the same way a core permission does. See
//! docs/decisions/0021-modules-and-the-dock.md.
//!
//! Gated on MANAGE_ROLES, the same bit as every other mutation in
//! `http::roles` - granting a module permission is a role-management act,
//! not a Dock one, so it stays on that surface's own gate rather than
//! `MANAGE_SERVER`. Kept in its own file purely for `roles.rs`'s file
//! budget, the same reasoning `messages_bulk`/`messages_bulk_window` split
//! on.

use super::space_owner::turn_for;
use axum::Router;
use axum::extract::{DefaultBodyLimit, Path, State};
use axum::http::StatusCode;
use axum::http::request::Parts;
use axum::routing::{get, put};
use serde::Serialize;

use super::AppState;
use super::error::ApiError;
use super::extract::require_manage_roles;
use super::extract::{AUTHED_READ, Authed, AuthedLimited, Json, enforce};
use super::messages::parse_uuid;
use super::role_ladder::Ladder;
use super::roles::caller_granted;
use crate::hub::Event;
use crate::ids::{RoleId, UserId};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{GrantModulePermissionError, GrantedModulePermission, ModulePermission};

const BODY_LIMIT: usize = 256;

/// The module-permission routes, mounted by [`super::router`].
pub fn routes() -> Router<AppState> {
    Router::new()
        .route("/roles/module-permissions", get(list_catalog))
        .route("/roles/module-permission-grants", get(list_all_grants))
        .route("/roles/{role_id}/module-permissions", get(list_role_grants))
        .route(
            "/roles/{role_id}/module-permissions/{module_id}/{perm_key}",
            put(grant).delete(revoke),
        )
        .layer(DefaultBodyLimit::max(BODY_LIMIT))
}

#[derive(Serialize)]
struct ModulePermissionDto {
    module_id: String,
    module_name: String,
    perm_key: String,
    name: String,
    description: String,
}

impl From<ModulePermission> for ModulePermissionDto {
    fn from(p: ModulePermission) -> Self {
        Self {
            module_id: p.module_id,
            module_name: p.module_name,
            perm_key: p.perm_key,
            name: p.name,
            description: p.description,
        }
    }
}

#[derive(Serialize)]
struct GrantedModulePermissionDto {
    module_id: String,
    perm_key: String,
}

impl From<GrantedModulePermission> for GrantedModulePermissionDto {
    fn from(g: GrantedModulePermission) -> Self {
        Self {
            module_id: g.module_id,
            perm_key: g.perm_key,
        }
    }
}

/// Every module permission any installed module currently declares - the
/// full catalog of module-scoped grantable rows, independent of any one
/// role.
async fn list_catalog(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<Vec<ModulePermissionDto>>, ApiError> {
    require_manage_roles(&state, ctx.user_id).await?;
    let rows = state.store.list_module_permissions().await?;
    Ok(Json(
        rows.into_iter().map(ModulePermissionDto::from).collect(),
    ))
}

#[derive(Serialize)]
struct RoleGrantDto {
    role_id: String,
    module_id: String,
    perm_key: String,
}

/// Every role's grants in one response, so a screen listing all roles does not fetch per role.
async fn list_all_grants(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<Vec<RoleGrantDto>>, ApiError> {
    require_manage_roles(&state, ctx.user_id).await?;
    let rows = state.store.all_role_module_permissions().await?;
    Ok(Json(
        rows.into_iter()
            .map(|(role_id, g)| RoleGrantDto {
                role_id: role_id.to_string(),
                module_id: g.module_id,
                perm_key: g.perm_key,
            })
            .collect(),
    ))
}

async fn list_role_grants(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
    Path(role_id): Path<String>,
) -> Result<Json<Vec<GrantedModulePermissionDto>>, ApiError> {
    require_manage_roles(&state, ctx.user_id).await?;
    let role_id = RoleId(parse_uuid(&role_id)?);
    let rows = state.store.role_module_permissions(role_id).await?;
    Ok(Json(
        rows.into_iter()
            .map(GrantedModulePermissionDto::from)
            .collect(),
    ))
}

/// Refuses unless the caller may change `perm_key` on `role`: the role sits below them on the
/// role ladder, and they hold the permission themselves or are an administrator, so MANAGE_ROLES
/// alone can neither mint a module permission nor reach a role above its holder.
async fn authorize_change(
    state: &AppState,
    caller: UserId,
    role: &crate::store::Role,
    module_perm: (&str, &str),
) -> Result<(), ApiError> {
    Ladder::of(state, caller).await?.reach(role)?;
    if caller_granted(state, caller)
        .await?
        .contains(Permissions::ADMINISTRATOR)
    {
        return Ok(());
    }
    let (module_id, perm_key) = module_perm;
    if state
        .store
        .user_has_module_permission(caller, module_id, perm_key)
        .await?
    {
        Ok(())
    } else {
        Err(ApiError::Forbidden)
    }
}

async fn grant(
    Authed(ctx): Authed,
    parts: Parts,
    Path((role_id, module_id, perm_key)): Path<(String, String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_roles(&state, ctx.user_id).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    require_manage_roles(&judging, ctx.user_id).await?;
    let role_id = RoleId(parse_uuid(&role_id)?);
    let role = judging
        .store
        .role(role_id)
        .await?
        .ok_or(ApiError::NotFound("role not found"))?;
    authorize_change(&judging, ctx.user_id, &role, (&module_id, &perm_key)).await?;

    match state
        .store
        .grant_module_permission_in(turn, role_id, &module_id, &perm_key)
        .await
    {
        Ok(()) => {
            state.hub.publish(Event::RoleChanged {
                role_id,
                change: None,
            });
            Ok(StatusCode::NO_CONTENT)
        }
        Err(GrantModulePermissionError::UnknownPermission) => Err(ApiError::NotFound(
            "no installed module declares that permission",
        )),
        Err(GrantModulePermissionError::Internal(e)) => Err(e.into()),
    }
}

async fn revoke(
    Authed(ctx): Authed,
    parts: Parts,
    Path((role_id, module_id, perm_key)): Path<(String, String, String)>,
    State(state): State<AppState>,
) -> Result<StatusCode, ApiError> {
    enforce(&state, &parts, Some(&ctx), Class::Write)?;
    require_manage_roles(&state, ctx.user_id).await?;
    let (judging, turn) = turn_for(&state, &ctx).await?;
    require_manage_roles(&judging, ctx.user_id).await?;
    let role_id = RoleId(parse_uuid(&role_id)?);
    // A missing role is skipped, not 404ed: revoking from it stays the idempotent no-op it was.
    if let Some(role) = judging.store.role(role_id).await? {
        authorize_change(&judging, ctx.user_id, &role, (&module_id, &perm_key)).await?;
    }

    state
        .store
        .revoke_module_permission_in(turn, role_id, &module_id, &perm_key)
        .await?;
    state.hub.publish(Event::RoleChanged {
        role_id,
        change: None,
    });
    Ok(StatusCode::NO_CONTENT)
}
