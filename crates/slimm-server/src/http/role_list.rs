// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `GET /roles`, and how much of each role its caller is shown.

use axum::extract::State;

use super::AppState;
use super::error::ApiError;
use super::extract::{AUTHED_READ, AuthedLimited, Json, require_manage_roles};
use super::roles::RoleDto;
use crate::ids::UserId;
use crate::permissions::Permissions;

/// Readable by `MANAGE_ROLES`, or by the read-only `VIEW_MODERATION_HISTORY` so a log bot can show
/// what a role change did. Somebody who manages roles in a channel only is answered too, since its
/// permission grid has a column per role, but with no more of each than that grid reads.
pub(super) async fn list(
    AuthedLimited(ctx): AuthedLimited<AUTHED_READ>,
    State(state): State<AppState>,
) -> Result<Json<Vec<RoleDto>>, ApiError> {
    let base = state.store.base_permissions(ctx.user_id).await?;
    let mut columns_only = false;
    if base.contains(Permissions::MANAGE_ROLES) {
        require_manage_roles(&state, ctx.user_id).await?;
    } else if !base.contains(Permissions::VIEW_MODERATION_HISTORY) {
        if !manages_roles_in_a_channel(&state, ctx.user_id).await? {
            return Err(ApiError::Forbidden);
        }
        columns_only = true;
    }
    let roles = state.store.list_roles_with_member_counts().await?;
    let shown = roles.into_iter().map(RoleDto::from);
    Ok(Json(match columns_only {
        true => shown.map(RoleDto::into_grid_column).collect(),
        false => shown.collect(),
    }))
}

/// Whether `user` holds `MANAGE_ROLES` in some channel they can view, by its own overwrites.
async fn manages_roles_in_a_channel(state: &AppState, user: UserId) -> anyhow::Result<bool> {
    let visible = state.store.visible_channels_with_permissions(user).await?;
    Ok(visible
        .iter()
        .any(|(_, held, _)| held.contains(Permissions::MANAGE_ROLES)))
}
