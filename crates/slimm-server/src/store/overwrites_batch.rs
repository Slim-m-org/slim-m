// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Applying several channel overwrites in one round trip: the permissions
//! grid needs to save every pending cell change in one request rather than
//! one `PUT .../overwrites/{kind}/{id}` per changed target.
//!
//! Escalation and existence checks stay in `http::overwrites`, the same
//! split `store::permissions::set_role_overwrite`/`set_member_overwrite`
//! already draw with their own callers: this module only persists, inside
//! one transaction so a partial failure never leaves the grid half-saved.

use uuid::Uuid;

use super::Store;
use super::permissions::{OverwritePair, overwrite_pair, set_overwrite};
use crate::ids::ChannelId;
use crate::permissions::Permissions;

/// One target's full replacement allow/deny pair.
pub struct OverwriteBatchEntry {
    pub target_type: &'static str,
    pub target_id: Uuid,
    pub allow: Permissions,
    pub deny: Permissions,
}

impl Store {
    /// Applies every entry in `entries` atomically, returning the pair each one replaced. The caller has already
    /// checked each entry's escalation and existence before calling this -
    /// see `http::overwrites::batch_set` - so a failure here is only ever a
    /// database error, never a refused entry.
    pub async fn set_channel_overwrites_batch(
        &self,
        channel_id: ChannelId,
        entries: &[OverwriteBatchEntry],
    ) -> anyhow::Result<Vec<OverwritePair>> {
        let mut tx = self.begin_write().await?;
        let mut was = Vec::with_capacity(entries.len());
        for entry in entries {
            let (kind, id) = (entry.target_type, entry.target_id);
            let pair = overwrite_pair(&mut tx, channel_id, kind, id).await?;
            was.push(pair.unwrap_or((Permissions::NONE, Permissions::NONE)));
            set_overwrite(
                &mut *tx,
                channel_id,
                entry.target_type,
                entry.target_id,
                entry.allow,
                entry.deny,
            )
            .await?;
        }
        super::category_overwrites::mark_unsynced(&mut *tx, channel_id).await?;
        super::voice_rooms::copy_lobby_overwrites_into_rooms(&mut tx, channel_id).await?;
        tx.commit().await?;
        Ok(was)
    }
}
