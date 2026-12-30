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
mod closing;
mod personal;
mod welcome;

pub(super) use blocked_authorship::forget_unblocked_author;
pub use bot_role::RetiredRole;
pub use bounded::Cleared;

use crate::ids::{ChannelId, MessageId, SessionId, UserId};

use super::DetachedForward;
use super::moderation_audit::ModerationAction;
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
}
