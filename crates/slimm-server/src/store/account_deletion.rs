// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Deleting an account: purge what is personal, keep what was shared, and
//! free the username.
//!
//! Split out of `sessions.rs` when that file crossed its recorded ceiling.
//! It is the natural seam - everything else there is about getting *into* an
//! account, and this is the one operation that ends one - and the file-budget
//! allowlist had named it as the obvious first split since the gate was
//! written.
//!
//! Not to be confused with [`super::removals`], which is a moderator taking
//! access away. That one deliberately leaves authorship intact; this one is
//! the account holder's own act and is the thing that anonymizes.

/// One checked statement run on the deletion transaction.
macro_rules! exec {
    ($tx:expr, $sql:literal $(, $arg:expr)* $(,)?) => {
        sqlx::query!($sql $(, $arg)*).execute(&mut **$tx).await?
    };
}

mod anonymize;
mod blocked_authorship;
mod bot_role;
mod bounded;
mod personal;
mod welcome;

pub(super) use blocked_authorship::forget_unblocked_author;
pub use bot_role::RetiredRole;
pub use bounded::Cleared;

use crate::ids::{ChannelId, MessageId, SessionId, UserId};
use crate::store::Turn;

use super::DetachedForward;
use super::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use super::space_owner::Handoff;
use super::{Store, now_ms};

/// What the app calls a person whose account is gone.
pub(crate) const DELETED_PERSON: &str = "Deleted user";

/// What a deletion leaves the caller to announce.
#[derive(Debug)]
pub struct DeletedAccount {
    /// Every session the account had, so their sockets close.
    pub revoked: Vec<SessionId>,
    /// Set when the account owned the Space and ownership passed on.
    pub handoff: Option<Handoff>,
    /// Messages whose reaction tallies lost this account's reactions.
    pub reactions_changed: Vec<(ChannelId, MessageId)>,
    /// Polls whose tallies lost this account's vote.
    pub polls_changed: Vec<(ChannelId, MessageId)>,
    /// Temporary rooms this account owned, now ownerless and renamed.
    pub rooms_renamed: Vec<ChannelId>,
    /// Messages rewritten without this account's name.
    pub rewritten: Vec<DetachedForward>,
    /// A deleted bot's own role, removed or renamed.
    pub bot_role: Option<RetiredRole>,
}

/// What has to be so for an account to be closed, asked again inside the closing transaction.
#[derive(Debug, Clone, Copy)]
pub(super) enum OnlyIf {
    Anyway,
    /// Still a trial last seen before this.
    IdleTrial(i64),
    /// Still waiting to be let in, since this or longer.
    HeldSince(i64),
}

/// Whose act closing an account is, for the moderation audit log.
#[derive(Debug, Clone, Copy)]
pub(super) struct CloseAudit<'a> {
    pub by: UserId,
    pub action: ModerationAction,
    pub reason: Option<&'a str>,
}

impl CloseAudit<'_> {
    fn deletion_by(admin: UserId) -> Self {
        Self {
            by: admin,
            action: ModerationAction::AccountDelete,
            reason: None,
        }
    }
}

enum CloseAttempt {
    Closed(ClosedAccount),
    /// The welcome rewrite failed, so the transaction was dropped with nothing saved.
    WelcomeFailed(sqlx::Error),
}

/// What closing an account leaves the caller to act on at once.
#[derive(Debug)]
pub struct ClosedAccount {
    /// Every session the account had, so their sockets close.
    pub revoked: Vec<SessionId>,
    /// Set when the account owned the Space and ownership passed on.
    pub handoff: Option<Handoff>,
    /// Messages rewritten without this account's name.
    pub rewritten: Vec<DetachedForward>,
    /// It still waited to be let in, so nobody ever heard of it.
    pub was_held: bool,
}

/// Why deleting an account was refused.
#[derive(Debug)]
pub enum DeleteAccountError {
    /// Doing it would leave other people in a deployment with no administrator
    /// and no way to appoint one.
    WouldStrandDeployment,
    /// The account does not exist, or has already been deleted.
    UserNotFound,
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for DeleteAccountError {
    fn from(err: sqlx::Error) -> Self {
        DeleteAccountError::Internal(err.into())
    }
}

impl From<anyhow::Error> for DeleteAccountError {
    fn from(err: anyhow::Error) -> Self {
        DeleteAccountError::Internal(err)
    }
}
/// What one go at the interrupted deletions did.
#[derive(Debug, Default)]
pub struct FinishedPurges {
    /// One for each account that is finished now, for open apps to hear of.
    pub cleared: Vec<Cleared>,
    pub failed: usize,
}

impl Store {
    /// Deletes an account end to end. Personal data (devices, sessions, tokens,
    /// reactions, read state, role memberships, member channel overwrites, reset
    /// codes, attachment uploader records) is purged; content left in shared
    /// scopes (messages, canvas) is kept but its authorship is cleared; and the
    /// user row is tombstoned and anonymized (name and profile fields cleared)
    /// so the username frees up and login is impossible. Returns the sessions
    /// that were revoked so the caller can close their live sockets, and any
    /// ownership hand-off for it to announce.
    ///
    /// Concurrency: the account is closed first, in one short transaction whose
    /// first statement is a write, so a login racing it serializes against it
    /// (see [`Store::open_session`]). Everything it authored is then cleared in
    /// bounded steps, each its own transaction, so other writers interleave; a
    /// write that lands from an in-flight request before those steps is
    /// cleared with the rest. A restart finishes a purge that stopped part way.
    ///
    /// Every authorship column is cleared here by hand, including
    /// `reports.reporter_id` and `reports.resolved_by`. Those two carry
    /// `ON DELETE SET NULL` in `0005_safety.sql` and it never fires: deletion
    /// here is a tombstone `UPDATE`, never a `DELETE FROM users`, so the
    /// constraint has nothing to trigger on. `ReportDto.reporter_id`'s own doc
    /// comment already promised "null once the reporter's account has been
    /// anonymized", which was not true of any code path until this cleared it.
    ///
    /// Deleting the Space owner hands ownership on in the same transaction; see
    /// [`super::space_owner::hand_on_owner`].
    ///
    /// Refuses to delete the last administrator, because that leaves a
    /// deployment nobody can administer and no recovery path: roles, invites
    /// and moderation all need a bit no live account would hold any more.
    /// Every other path that can remove an administrator already checked this;
    /// account deletion was the one that did not.
    ///
    /// That refusal only applies while somebody would actually be stranded.
    /// The last user of a deployment deleting themselves leaves nobody to
    /// administer, but also nobody to care, and refusing there would trap the
    /// one person who most clearly has the right to leave. Bots and webhooks
    /// left behind are not people anyone strands.
    pub async fn delete_account(
        &self,
        user_id: UserId,
    ) -> Result<DeletedAccount, DeleteAccountError> {
        self.purge_account(user_id, None).await
    }

    /// [`Store::delete_account`] as an administrator's act on somebody else's
    /// account: the same purge, plus an `account_delete` row in the moderation
    /// audit log written in the same transaction, since nothing undoes it.
    pub async fn delete_account_by_admin(
        &self,
        user_id: UserId,
        deleted_by: UserId,
    ) -> Result<DeletedAccount, DeleteAccountError> {
        self.purge_account(user_id, Some(deleted_by)).await
    }

    async fn purge_account(
        &self,
        user_id: UserId,
        audited_by: Option<UserId>,
    ) -> Result<DeletedAccount, DeleteAccountError> {
        let closed = self.close_account(user_id, audited_by).await?;
        let cleared = self.clear_account(user_id).await;
        Ok(DeletedAccount {
            revoked: closed.revoked,
            handoff: closed.handoff,
            reactions_changed: cleared.reactions_changed,
            polls_changed: cleared.polls_changed,
            rooms_renamed: cleared.rooms_renamed,
            bot_role: cleared.bot_role,
            rewritten: closed.rewritten,
        })
    }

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

    /// The second half of a deletion. The account is already closed, so a failed clean-up is
    /// left to the sweep rather than reported as a failed delete.
    pub async fn clear_account(&self, user_id: UserId) -> Cleared {
        match self.clear_closed_account(user_id).await {
            Ok(cleared) => cleared,
            Err(err) => {
                tracing::warn!(error = %err, "account clean-up stopped part way; the sweep will finish it");
                Cleared::default()
            }
        }
    }

    /// Finishes every purge a stopped server left part way, once it has sat for `stale_ms`, the
    /// oldest first. One that fails is logged and does not hold back the others.
    pub async fn finish_interrupted_account_purges(
        &self,
        stale_ms: i64,
    ) -> anyhow::Result<FinishedPurges> {
        let before = now_ms() - stale_ms;
        let pending = sqlx::query_scalar!(
            r#"SELECT user_id AS "user_id!: UserId" FROM account_purges
               WHERE started_at <= ? ORDER BY started_at"#,
            before
        )
        .fetch_all(&self.pool)
        .await?;
        let mut purges = FinishedPurges::default();
        for user_id in pending {
            match self.clear_closed_account(user_id).await {
                Ok(cleared) => purges.cleared.push(cleared),
                Err(err) => {
                    purges.failed += 1;
                    tracing::warn!(error = %err, %user_id, "could not finish an account deletion");
                }
            }
        }
        Ok(purges)
    }

    /// Members whose module data has not been purged yet.
    pub async fn pending_module_data_purges(&self) -> anyhow::Result<Vec<UserId>> {
        Ok(sqlx::query_scalar!(
            r#"SELECT user_id AS "user_id!: UserId" FROM module_data_purges ORDER BY started_at"#
        )
        .fetch_all(&self.pool)
        .await?)
    }

    /// Records that every module's data about `user_id` is purged.
    pub async fn finish_module_data_purge(&self, user_id: UserId) -> anyhow::Result<()> {
        sqlx::query!("DELETE FROM module_data_purges WHERE user_id = ?", user_id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// The bounded clean-up after [`Self::close_account`]; idempotent, so a resumed run repeats it safely.
    async fn clear_closed_account(&self, user_id: UserId) -> anyhow::Result<bounded::Cleared> {
        let mut cleared = bounded::clear_authored_content(self, user_id).await?;
        let mut tx = self.begin_write().await?;
        cleared.rooms_renamed = anonymize::anonymize_authored_content(&mut tx, user_id).await?;
        // Before the account's own overwrites go: removing a role writes some.
        cleared.bot_role = bot_role::retire_bot_role(&mut tx, user_id).await?;
        personal::purge_personal_data(&mut tx, user_id).await?;
        sqlx::query!("DELETE FROM account_purges WHERE user_id = ?", user_id)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(cleared)
    }

    /// Closes the account in one short transaction: sessions and credentials
    /// gone, the user row tombstoned, ownership passed on, and the purge recorded
    /// as pending.
    async fn close_account(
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

    pub(super) async fn close_account_in(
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
        let was_held: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM pending_members WHERE user_id = ? AND held = 1)",
        )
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
        let covered = super::discord_import::covered_by_ban(&mut tx, user_id).await?;
        // Nobody let them in, so what they linked says nothing about what was copied from there.
        super::join_checks::drop_links_of_waiting(&mut tx, user_id).await?;
        // Whoever goes must not come back as a stranger with the next copy of their Discord server.
        let own_request = audit.is_none() && matches!(only, OnlyIf::Anyway);
        let discord_ids =
            super::discord_import::discord_ids_of(&mut tx, user_id, own_request).await?;
        super::discord_import::block_people(&mut tx, &discord_key, &discord_ids).await?;
        super::discord_import::block_slack_link(&mut tx, &discord_key, user_id, own_request)
            .await?;
        // After the blocks, which must not read this as the account having been anybody.
        super::discord_import::remember_ban(&mut tx, user_id, &covered).await?;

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
                 username = ?, display_name = 'Deleted User',
                 status_text = NULL, pronouns = NULL, about = NULL,
                 profile_color = NULL, profile_color_rgb = NULL,
                 profile_ring = NULL, call_tile = NULL, call_tile_rgb = NULL,
                 avatar_updated_at = NULL, banner_updated_at = NULL, last_online_at = NULL
             WHERE id = ?",
            now,
            tombstone,
            user_id
        )
        .execute(&mut *tx)
        .await?;

        // Refused only while somebody else would be stranded; see the note.
        if super::roles::administrator_count(&mut tx).await? == 0 {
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

        let handoff = super::space_owner::hand_on_owner(&mut tx).await?.handoff;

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
            "SELECT EXISTS (SELECT 1 FROM pending_members p WHERE p.user_id = ? AND p.held = 1
                 AND p.since <= ?
                 AND NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = p.user_id))",
            since,
        ),
    };
    sqlx::query_scalar(sql)
        .bind(user_id)
        .bind(at)
        .fetch_one(conn)
        .await
}
