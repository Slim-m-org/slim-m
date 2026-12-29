// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Letting somebody back in: an administrator lifting a removal, or a kick ending at sign-in.

use sqlx::SqliteConnection;

use crate::ids::UserId;
use crate::store::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use crate::store::{Store, Turn, now_ms};

/// A removal that was lifted.
#[derive(Debug)]
pub struct Lifted {
    pub is_kick: bool,
    /// Whom the ban of a deleted account covered, as copied people. Nothing here names them anymore.
    pub people: Vec<i64>,
}

impl Store {
    /// Lets a removed member back in. `false` if they were not removed.
    ///
    /// A human's sessions stay revoked: readmission restores the right to
    /// sign in, not the credentials on whatever devices were signed in at the
    /// time. That reasoning is vacuous for a bot, which has no sign-in to
    /// retry - its token *is* its only credential, so leaving its session
    /// revoked would make restoring it a member-list fiction that still
    /// 401s on the next request. So a bot's session is the one exception: if
    /// it still backs a live (non-revoked) `bot_tokens` row, restoring
    /// un-revokes it too. A token an admin revoked before the removal stays
    /// dead, because that row's `revoked_at` is already set and the join
    /// below excludes it - restoring reverses the removal, not an earlier,
    /// unrelated revocation.
    ///
    /// Deleting the row is what lifts the removal, so the act itself is only
    /// recorded in `moderation_audit_log` - and only when there was something
    /// to lift, since restoring somebody who was never removed did nothing.
    pub async fn restore_to_space(
        &self,
        user_id: UserId,
        restored_by: UserId,
    ) -> anyhow::Result<bool> {
        Ok(self.lift_removal(user_id, restored_by).await?.is_some())
    }

    /// [`Self::restore_to_space`], answering whether what it lifted was a kick.
    pub async fn lift_removal(
        &self,
        user_id: UserId,
        restored_by: UserId,
    ) -> anyhow::Result<Option<bool>> {
        let turn = self.turn().await?;
        let lifted = self.lift_removal_in(turn, user_id, restored_by).await?;
        Ok(lifted.map(|lifted| lifted.is_kick))
    }

    /// [`Self::lift_removal`] in a turn the caller judged under.
    pub async fn lift_removal_in(
        &self,
        Turn { mut tx, .. }: Turn,
        user_id: UserId,
        restored_by: UserId,
    ) -> anyhow::Result<Option<Lifted>> {
        // Read in its turn, so that it is never older than the removal it lifts.
        let now = now_ms();

        let lifted = sqlx::query_scalar!(
            r#"DELETE FROM space_removals WHERE user_id = ? RETURNING may_return AS "kick!: bool""#,
            user_id
        )
        .fetch_optional(&mut *tx)
        .await?;
        let mut people = Vec::new();
        if lifted.is_some() {
            people = crate::store::discord_import::forget_ban(&mut tx, user_id).await?;
            unrevoke_live_bot_session(&mut tx, user_id).await?;
            crate::store::join_checks::unban_marks(&mut tx, user_id, now).await?;
            record_moderation_audit(
                &mut tx,
                ModerationAudit {
                    actor_id: restored_by,
                    subject_id: user_id,
                    action: ModerationAction::Restore,
                    reason: None,
                    until: None,
                    created_at: now,
                },
            )
            .await?;
        }

        tx.commit().await?;
        if lifted.is_some() {
            self.alarms.join_notice.ring();
        }
        Ok(lifted.map(|is_kick| Lifted { is_kick, people }))
    }
}

/// Ends a kick for somebody who is signing in; whether there was one. While
/// new members are being kept out, those who were kicked stay out as well.
pub(in crate::store) async fn end_kick(
    conn: &mut SqliteConnection,
    user_id: UserId,
) -> Result<bool, sqlx::Error> {
    let ended = sqlx::query!(
        "DELETE FROM space_removals WHERE user_id = ? AND may_return = 1
         AND NOT EXISTS (SELECT 1 FROM space_settings WHERE id = 1 AND joins_paused = 1)",
        user_id
    )
    .execute(&mut *conn)
    .await?;
    Ok(ended.rows_affected() > 0)
}

/// Un-revokes the session behind `user_id`'s live bot token, if it is a bot
/// and has one.
///
/// Scoped by joining on `bot_tokens.revoked_at IS NULL`, so this only ever
/// touches the one session an active bot token still points at - never a
/// human's session, and never a bot session whose token was independently
/// revoked before the removal it is now being lifted from. A no-op for a
/// human, and for a bot with no live token, since the `UPDATE` then matches
/// nothing.
async fn unrevoke_live_bot_session(
    tx: &mut SqliteConnection,
    user_id: UserId,
) -> Result<(), sqlx::Error> {
    sqlx::query!(
        "UPDATE sessions SET revoked_at = NULL
         WHERE revoked_at IS NOT NULL
           AND id IN (
             SELECT session_id FROM bot_tokens
             WHERE bot_user_id = ? AND revoked_at IS NULL
           )",
        user_id
    )
    .execute(&mut *tx)
    .await?;
    Ok(())
}
