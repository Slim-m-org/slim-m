// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The first half of a deletion, in one short transaction: sessions and credentials gone, the
//! user row tombstoned, ownership passed on and the clean-up recorded as pending.

use super::{
    CloseAudit, ClosedAccount, DELETED_PERSON, DeleteAccountError, OnlyIf, personal, welcome,
};
use crate::ids::{SessionId, UserId};
use crate::store::moderation_audit::{ModerationAudit, record_moderation_audit};
use crate::store::{Store, Turn, now_ms};

enum CloseAttempt {
    Closed(ClosedAccount),
    /// The welcome rewrite failed, so the transaction was dropped with nothing saved.
    WelcomeFailed(sqlx::Error),
}

impl Store {
    /// The first half of a deletion: the account is closed and its sessions revoked, and the
    /// bounded clean-up is left for [`Store::clear_account`], which a caller can run apart.
    pub async fn close_account_for_deletion(
        &self,
        user_id: UserId,
        audited_by: Option<UserId>,
    ) -> Result<ClosedAccount, DeleteAccountError> {
        self.close_account(user_id, audited_by).await
    }

    /// [`Self::close_account_for_deletion`] in a turn the caller judged under. Ask for
    /// [`Store::discord_key`] before taking it: its first use is a write.
    pub async fn close_account_for_deletion_in(
        &self,
        turn: Turn,
        user_id: UserId,
        audited_by: Option<UserId>,
    ) -> Result<ClosedAccount, DeleteAccountError> {
        let audit = audited_by.map(CloseAudit::deletion_by);
        self.close_account_in(turn, user_id, audit, OnlyIf::Anyway)
            .await
    }

    /// Closes the account in one short transaction: sessions and credentials
    /// gone, the user row tombstoned, ownership passed on, and the purge recorded
    /// as pending.
    pub(super) async fn close_account(
        &self,
        user_id: UserId,
        audited_by: Option<UserId>,
    ) -> Result<ClosedAccount, DeleteAccountError> {
        self.close_account_if_idle(user_id, audited_by, None).await
    }

    /// [`Self::close_account`], first re-checking inside its transaction that the account is still a
    /// trial last seen before `idle_before`; otherwise it answers `UserNotFound` and changes nothing.
    pub(crate) async fn close_account_if_idle(
        &self,
        user_id: UserId,
        audited_by: Option<UserId>,
        idle_before: Option<i64>,
    ) -> Result<ClosedAccount, DeleteAccountError> {
        self.discord_key().await?;
        let turn = self.turn().await?;
        let audit = audited_by.map(CloseAudit::deletion_by);
        let only = idle_before.map_or(OnlyIf::Anyway, OnlyIf::IdleTrial);
        self.close_account_in(turn, user_id, audit, only).await
    }

    pub(in crate::store) async fn close_account_in(
        &self,
        turn: Turn,
        user_id: UserId,
        audit: Option<CloseAudit<'_>>,
        only: OnlyIf,
    ) -> Result<ClosedAccount, DeleteAccountError> {
        let first = self
            .try_close_account(turn, user_id, audit, only, true)
            .await?;
        let err = match first {
            CloseAttempt::Closed(closed) => return Ok(closed),
            CloseAttempt::WelcomeFailed(err) => err,
        };
        // Nobody is kept from closing their account by the rewrite of a greeting.
        tracing::warn!(%user_id, error = %err, "could not rewrite a closing account's welcome post");
        let turn = self.turn().await?;
        match self
            .try_close_account(turn, user_id, audit, only, false)
            .await?
        {
            CloseAttempt::Closed(closed) => Ok(closed),
            CloseAttempt::WelcomeFailed(err) => Err(err.into()),
        }
    }

    /// One whole transaction of [`Self::close_account_if_idle`]. A failed welcome rewrite
    /// saves nothing, because SQLite may have ended the transaction along with the statement.
    async fn try_close_account(
        &self,
        turn: Turn,
        user_id: UserId,
        audit: Option<CloseAudit<'_>>,
        only: OnlyIf,
        rewrite_welcome: bool,
    ) -> Result<CloseAttempt, DeleteAccountError> {
        let discord_key = turn.store().discord_key().await?;
        let Turn { mut tx, .. } = turn;
        let now = now_ms();
        if !still_so(&mut tx, user_id, only).await? {
            return Err(DeleteAccountError::UserNotFound);
        }

        let live = sqlx::query_scalar!(
            r#"SELECT 1 AS "one!: i64" FROM users WHERE id = ? AND deleted_at IS NULL"#,
            user_id
        )
        .fetch_optional(&mut *tx)
        .await?;
        if live.is_none() {
            return Err(DeleteAccountError::UserNotFound);
        }
        let was_held: bool =
            sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM held_members WHERE user_id = ?)")
                .bind(user_id)
                .fetch_one(&mut *tx)
                .await?;

        // Already-revoked sessions are returned too: a quiet revoke leaves its socket open.
        let revoked: Vec<SessionId> = sqlx::query!(
            r#"UPDATE sessions SET revoked_at = ? WHERE user_id = ?
               RETURNING id AS "id!: SessionId""#,
            now,
            user_id
        )
        .fetch_all(&mut *tx)
        .await?
        .into_iter()
        .map(|row| row.id)
        .collect();

        personal::purge_credentials(&mut tx, user_id).await?;
        let covered = crate::store::discord_import::covered_by_ban(&mut tx, user_id).await?;
        // Nobody let them in, so what they linked says nothing about what was copied from there.
        crate::store::join_checks::drop_links_of_waiting(&mut tx, user_id).await?;
        // Whoever goes must not come back as a stranger with the next copy of their Discord server.
        let own_request = audit.is_none() && matches!(only, OnlyIf::Anyway);
        let discord_ids =
            crate::store::discord_import::discord_ids_of(&mut tx, user_id, own_request).await?;
        crate::store::discord_import::block_people(&mut tx, &discord_key, &discord_ids).await?;
        crate::store::discord_import::block_slack_link(&mut tx, &discord_key, user_id, own_request)
            .await?;
        // After the blocks, which must not read this as the account having been anybody.
        crate::store::discord_import::remember_ban(&mut tx, user_id, &covered).await?;

        // Before the tombstone takes the username.
        let rewritten = if rewrite_welcome {
            match welcome::rewrite_welcome(&mut tx, user_id).await {
                Ok(rewritten) => rewritten,
                Err(err) => return Ok(CloseAttempt::WelcomeFailed(err)),
            }
        } else {
            Vec::new()
        };

        // The live-username index excludes tombstones, so the name frees up.
        let tombstone = format!("deleted-{user_id}");
        sqlx::query!(
            "UPDATE users
             SET deleted_at = ?, is_anonymized = 1, password_hash = NULL,
                 username = ?, display_name = ?,
                 status_text = NULL, pronouns = NULL, about = NULL,
                 profile_color = NULL, profile_color_rgb = NULL,
                 profile_ring = NULL, call_tile = NULL, call_tile_rgb = NULL,
                 call_tile_picture_updated_at = NULL, call_tile_picture_chosen = NULL,
                 avatar_updated_at = NULL, banner_updated_at = NULL, last_online_at = NULL
             WHERE id = ?",
            now,
            tombstone,
            DELETED_PERSON,
            user_id
        )
        .execute(&mut *tx)
        .await?;

        // Refused only while somebody else would be stranded; see the note.
        if crate::store::roles::administrator_count(&mut tx).await? == 0 {
            let others = sqlx::query_scalar!(
                r#"SELECT COUNT(*) AS "n!: i64" FROM users
                   WHERE deleted_at IS NULL AND is_bot = 0 AND is_webhook = 0 AND id != ?"#,
                user_id
            )
            .fetch_one(&mut *tx)
            .await?;
            if others > 0 {
                return Err(DeleteAccountError::WouldStrandDeployment);
            }
        }

        let handoff = crate::store::space_owner::hand_on_owner(&mut tx)
            .await?
            .handoff;

        if let Some(audit) = audit {
            record_moderation_audit(
                &mut tx,
                ModerationAudit {
                    actor_id: audit.by,
                    subject_id: user_id,
                    action: audit.action,
                    reason: audit.reason,
                    until: None,
                    created_at: now,
                },
            )
            .await?;
        }

        sqlx::query!(
            "INSERT INTO account_purges (user_id, started_at) VALUES (?, ?)
             ON CONFLICT (user_id) DO UPDATE SET started_at = excluded.started_at",
            user_id,
            now
        )
        .execute(&mut *tx)
        .await?;
        sqlx::query!(
            "INSERT INTO module_data_purges (user_id, started_at) VALUES (?, ?)
             ON CONFLICT (user_id) DO UPDATE SET started_at = excluded.started_at",
            user_id,
            now
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(CloseAttempt::Closed(ClosedAccount {
            revoked,
            handoff,
            rewritten,
            was_held,
        }))
    }
}

async fn still_so(
    conn: &mut sqlx::SqliteConnection,
    user_id: UserId,
    only: OnlyIf,
) -> sqlx::Result<bool> {
    let (sql, at) = match only {
        OnlyIf::Anyway => return Ok(true),
        OnlyIf::IdleTrial(before) => (
            "SELECT EXISTS (SELECT 1 FROM sweepable_trials WHERE user_id = ? AND last_seen_at < ?)",
            before,
        ),
        OnlyIf::HeldSince(since) => (
            "SELECT EXISTS (SELECT 1 FROM held_members h WHERE h.user_id = ?
                 AND h.since <= ?
                 AND NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = h.user_id))",
            since,
        ),
    };
    sqlx::query_scalar(sql)
        .bind(user_id)
        .bind(at)
        .fetch_one(conn)
        .await
}
