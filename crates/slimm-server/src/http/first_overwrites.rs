// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The overwrites a channel or category is made with, judged before it exists.
//!
//! They differ from an edit in one point: the role ladder is not run on their targets. Nobody
//! loses anything in a place that is new, so a bot may shut a new channel to everybody and open
//! it to the server's owner. What they grant is still bounded by what the caller holds, and an
//! overwrite of the caller's own still gives nothing their roles give.

use std::collections::HashSet;

use super::AppState;
use super::error::ApiError;
use super::overwrite_batch::{BatchOverwriteEntry, MAX_BATCH_ENTRIES};
use super::overwrites::{
    Target, check_bits, parse_target, reach_target, refuse_ungrantable, require_member_target,
};
use super::role_ladder::Ladder;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::OverwriteBatchEntry;

/// `held` is what the caller holds outside any channel.
pub(super) async fn judge(
    state: &AppState,
    caller: UserId,
    held: Permissions,
    asked: &[BatchOverwriteEntry],
) -> Result<Vec<OverwriteBatchEntry>, ApiError> {
    if !held.contains(Permissions::MANAGE_ROLES) {
        return Err(ApiError::Forbidden);
    }
    if asked.len() > MAX_BATCH_ENTRIES {
        return Err(ApiError::BadRequest("too many overwrites in one batch"));
    }
    let ladder = Ladder::of(state, caller).await?;
    let mut named = HashSet::new();
    let mut rows = Vec::with_capacity(asked.len());
    for item in asked {
        let target = parse_target(&item.kind, &item.id)?;
        let (allow, deny) = item.bits();
        check_bits(allow, deny)?;
        refuse_ungrantable(held, allow)?;
        let (target_type, target_id) = match target {
            Target::Role(role) => {
                let role_is_there = state.store.role(role).await?.is_some();
                if !role_is_there {
                    return Err(ApiError::NotFound("role not found"));
                }
                ("role", role.0)
            }
            Target::Member(user) => {
                require_member_target(state, user).await?;
                if user == caller {
                    reach_target(state, &ladder, caller, target, allow).await?;
                }
                ("member", user.0)
            }
        };
        if !named.insert((target_type, target_id)) {
            return Err(ApiError::BadRequest(
                "the overwrites cannot name the same role or member more than once",
            ));
        }
        rows.push(OverwriteBatchEntry {
            target_type,
            target_id,
            allow,
            deny,
        });
    }
    Ok(rows)
}
