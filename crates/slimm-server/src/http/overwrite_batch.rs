// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `PUT /channels/{channel_id}/overwrites`: several targets' overwrites, written together.

use axum::Extension;
use axum::extract::{Path, State};
use axum::http::request::Parts;
use serde::Deserialize;

use super::AppState;
use super::admin_audit::PermissionChanges;
use super::discord_rights::{Rows, gives_without_rank};
use super::error::ApiError;
use super::extract::{AuthedLimited, Json, WRITE};
use super::messages::parse_uuid;
use super::overwrite_changes::{publish_changed, visible_before};
use super::overwrites::{
    OverwriteDto, OverwritesDto, Target, check_bits, parse_target, reach_target,
    refuse_ungrantable, require_member_target, require_writable_here,
};
use super::role_ladder::Ladder;
use super::space_owner::turn_for;
use crate::ids::ChannelId;
use crate::permissions::Permissions;
use crate::store::OverwriteBatchEntry;

/// One entry of a [`batch_set`] request: same shape as `SetOverwriteRequest`
/// with the target folded in, since a batch names several.
#[derive(Deserialize)]
pub(in crate::http) struct BatchOverwriteEntry {
    pub(in crate::http) kind: String,
    pub(in crate::http) id: String,
    #[serde(default)]
    pub(in crate::http) allow: i64,
    #[serde(default)]
    pub(in crate::http) deny: i64,
    /// Takes the row away instead of leaving an empty one; `allow` and `deny` are then not read.
    #[serde(default)]
    pub(in crate::http) remove: bool,
}

impl BatchOverwriteEntry {
    pub(in crate::http) fn bits(&self) -> (Permissions, Permissions) {
        match self.remove {
            true => (Permissions::NONE, Permissions::NONE),
            false => (
                Permissions::from_bits(self.allow),
                Permissions::from_bits(self.deny),
            ),
        }
    }
}

#[derive(Deserialize)]
pub(in crate::http) struct BatchSetRequest {
    pub(in crate::http) overwrites: Vec<BatchOverwriteEntry>,
}

/// A grid has one column per principal shown on a channel, and a deployment
/// with more than this many roles and members combined has bigger problems
/// than this cap; kept well inside `BODY_LIMIT` regardless.
pub(in crate::http) const MAX_BATCH_ENTRIES: usize = 64;

/// Applies every entry of [`BatchSetRequest::overwrites`] in one request:
/// the permissions grid's save button, batching a pending set of cell
/// changes across every column into one atomic write rather than one `PUT`
/// per changed target. Every entry is checked - unknown bits, target
/// existence, and the same escalation math `set` applies - before any of
/// them writes, so a batch either lands in full or is refused in full.
pub(super) async fn batch_set(
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    parts: Parts,
    Path(channel_id): Path<String>,
    State(state): State<AppState>,
    Json(req): Json<BatchSetRequest>,
) -> Result<(Extension<PermissionChanges>, Json<OverwritesDto>), ApiError> {
    let channel_id = ChannelId(parse_uuid(&channel_id)?);
    let (state, turn) = turn_for(&state, &ctx).await?;
    let caller_permissions = require_writable_here(&state, ctx.user_id, channel_id).await?;

    if req.overwrites.len() > MAX_BATCH_ENTRIES {
        return Err(ApiError::BadRequest("too many overwrites in one batch"));
    }

    let ladder = Ladder::of(&state, ctx.user_id).await?;
    let mut named = std::collections::HashSet::new();
    let mut removed = Vec::new();
    let mut entries = Vec::with_capacity(req.overwrites.len());
    let mut targets = Vec::with_capacity(req.overwrites.len());
    for item in &req.overwrites {
        let target = parse_target(&item.kind, &item.id)?;
        let (allow, deny) = item.bits();
        check_bits(allow, deny)?;

        let (target_type, target_id): (&'static str, uuid::Uuid) = match target {
            Target::Role(role_id) => ("role", role_id.0),
            Target::Member(user_id) => ("member", user_id.0),
        };
        if !named.insert((target_type, target_id)) {
            return Err(ApiError::BadRequest(
                "a batch cannot name the same role or member more than once",
            ));
        }
        match target {
            Target::Role(role_id) if state.store.role(role_id).await?.is_none() => {
                return Err(ApiError::NotFound("role not found"));
            }
            Target::Member(user_id) => require_member_target(&state, user_id).await?,
            Target::Role(_) => {}
        }

        // Compares against what the write really grants, denies included; see `set`.
        let (old_allow, old_deny) = state
            .store
            .overwrite_for(channel_id, target_type, target_id)
            .await?
            .unwrap_or((Permissions::NONE, Permissions::NONE));
        let granted = allow.remove(old_allow).union(old_deny.remove(deny));
        refuse_ungrantable(caller_permissions, granted)?;
        let rows = Rows {
            before: (old_allow, old_deny),
            after: (allow, deny),
        };
        let is_other = matches!(target, Target::Member(user) if user != ctx.user_id);
        if !is_other || item.remove || !gives_without_rank(&parts, rows) {
            reach_target(&state, &ladder, ctx.user_id, target, granted).await?;
        }

        targets.push(target);
        entries.push(OverwriteBatchEntry {
            target_type,
            target_id,
            allow,
            deny,
        });
        if item.remove {
            removed.push((target_type, target_id));
        }
    }

    let before = visible_before(&state, &[channel_id], &targets).await?;
    let was = state
        .store
        .change_channel_overwrites(turn, channel_id, &entries, &removed)
        .await?;
    publish_changed(&state, before);

    let overwrites = state
        .store
        .channel_overwrites(channel_id)
        .await?
        .into_iter()
        .map(|o| OverwriteDto {
            kind: o.target_type,
            id: o.target_id.to_string(),
            allow: o.allow.bits(),
            deny: o.deny.bits(),
        })
        .collect();
    Ok((
        PermissionChanges::of_batch(&entries, &was).recorded(),
        Json(OverwritesDto {
            overwrites,
            synced: Some(false),
        }),
    ))
}
