// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Giving a member a role, and taking a channel overwrite away.

use uuid::Uuid;

use super::{OverwritePair, overwrite_pair};
use crate::ids::{ChannelId, RoleId, UserId};
use crate::store::{Store, Turn};

impl Store {
    /// Grants a role to a member. Idempotent, and never stores `@everyone`, which everyone holds.
    pub async fn assign_role(&self, user_id: UserId, role_id: RoleId) -> anyhow::Result<bool> {
        let turn = self.turn().await?;
        self.assign_role_in(turn, user_id, role_id).await
    }

    /// Records that a person, not a bot or an invite, gave this member the role.
    pub async fn mark_role_given_by_hand(
        &self,
        user_id: UserId,
        role_id: RoleId,
        giver: UserId,
    ) -> anyhow::Result<bool> {
        let marked = sqlx::query(
            "UPDATE member_roles SET given_by_hand = 1 \
             WHERE user_id = ?1 AND role_id = ?2 AND given_by_hand = 0 \
               AND EXISTS (SELECT 1 FROM users WHERE id = ?3 AND is_bot = 0 AND is_webhook = 0)",
        )
        .bind(user_id)
        .bind(role_id)
        .bind(giver)
        .execute(&self.writer)
        .await?;
        Ok(marked.rows_affected() > 0)
    }

    /// [`Self::assign_role`] in a turn the caller judged under.
    pub async fn assign_role_in(
        &self,
        Turn { mut tx, .. }: Turn,
        user_id: UserId,
        role_id: RoleId,
    ) -> anyhow::Result<bool> {
        let inserted = sqlx::query!(
            "INSERT OR IGNORE INTO member_roles (user_id, role_id)
             SELECT ?, id FROM roles WHERE id = ? AND is_everyone = 0",
            user_id,
            role_id
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        tx.commit().await?;
        Ok(inserted > 0)
    }

    /// Clears a channel's role overwrite. Idempotent: clearing one that is
    /// not set still succeeds, the same as removing a reaction that is not
    /// there does.
    pub async fn delete_role_overwrite(
        &self,
        channel_id: ChannelId,
        role_id: RoleId,
    ) -> anyhow::Result<Option<OverwritePair>> {
        self.delete_overwrite(channel_id, "role", role_id.0).await
    }

    /// Clears a channel's member overwrite. Idempotent, the same way.
    pub async fn delete_member_overwrite(
        &self,
        channel_id: ChannelId,
        user_id: UserId,
    ) -> anyhow::Result<Option<OverwritePair>> {
        self.delete_overwrite(channel_id, "member", user_id.0).await
    }

    async fn delete_overwrite(
        &self,
        channel_id: ChannelId,
        target_type: &str,
        target_id: Uuid,
    ) -> anyhow::Result<Option<OverwritePair>> {
        let mut tx = self.begin_write().await?;
        let was = overwrite_pair(&mut tx, channel_id, target_type, target_id).await?;
        sqlx::query!(
            "DELETE FROM channel_overwrites
             WHERE channel_id = ? AND target_type = ? AND target_id = ?",
            channel_id,
            target_type,
            target_id
        )
        .execute(&mut *tx)
        .await?;
        crate::store::category_overwrites::mark_unsynced(&mut *tx, channel_id).await?;
        crate::store::voice_rooms::copy_lobby_overwrites_into_rooms(&mut tx, channel_id).await?;
        tx.commit().await?;
        Ok(was)
    }
}
