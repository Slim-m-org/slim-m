// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Trial accounts: a username and a session, no password, removed after a week without a visit.
//!
//! A trial account is a normal `users` row plus a `trial_accounts` row; deleting that row is
//! what makes it a normal account. See `docs/decisions` for why the password is optional here.

use std::collections::HashSet;

use anyhow::Context;

use super::invites::{record_redemption, spend_invite};
use super::join_checks::{Arrival, NewArrival, begin};
use super::{Account, Store, now_ms};
use crate::ids::UserId;

/// Live trial accounts one space holds at a time, so a leaked invite cannot fill the member list.
pub const MAX_LIVE_TRIAL_ACCOUNTS: i64 = 200;
/// A trial account idle this long is deleted.
pub const TRIAL_IDLE_MS: i64 = 7 * 24 * 60 * 60 * 1000;
/// Activity is recorded at most this often, so a busy socket does not write on every connect.
pub const TRIAL_SEEN_STEP_MS: i64 = 60 * 60 * 1000;

/// Why a trial signup was refused.
#[derive(Debug)]
pub enum TrialSignupError {
    /// The space has not turned trial accounts on, or is not claimed yet.
    Disabled,
    /// The code is missing, spent, expired, revoked, or not marked for trials.
    InviteUnusable,
    UsernameTaken,
    JoinsPaused,
    /// The space already holds [`MAX_LIVE_TRIAL_ACCOUNTS`].
    Full,
    Internal(anyhow::Error),
}

impl From<sqlx::Error> for TrialSignupError {
    fn from(err: sqlx::Error) -> Self {
        Self::Internal(err.into())
    }
}

impl From<anyhow::Error> for TrialSignupError {
    fn from(err: anyhow::Error) -> Self {
        Self::Internal(err)
    }
}

impl Store {
    /// Whether the space lets an invite that allows it create trial accounts.
    pub async fn trial_accounts_enabled(&self) -> anyhow::Result<bool> {
        let enabled: Option<bool> =
            sqlx::query_scalar("SELECT trial_accounts FROM space_settings WHERE id = 1")
                .fetch_optional(&self.pool)
                .await
                .context("read trial accounts setting")?;
        Ok(enabled.unwrap_or(false))
    }

    /// Creates a passwordless account through a trial invite, spending the invite in the same
    /// transaction; any role the invite grants is deliberately not applied.
    pub async fn register_trial_account(
        &self,
        username: &str,
        display_name: &str,
        invite_code: &str,
        arrival: &Arrival,
        signup_key_hash: Option<&str>,
    ) -> Result<Account, TrialSignupError> {
        // Before the turn: its first use is a write.
        let marks_key = self.join_marks_key().await?;
        let id = UserId::generate();
        let now = now_ms();
        let mut tx = self.begin_write().await?;

        let enabled: Option<bool> =
            sqlx::query_scalar("SELECT trial_accounts FROM space_settings WHERE id = 1")
                .fetch_optional(&mut *tx)
                .await?;
        let claimed: Option<i64> =
            sqlx::query_scalar("SELECT 1 FROM roles WHERE is_everyone = 1 LIMIT 1")
                .fetch_optional(&mut *tx)
                .await?;
        if !enabled.unwrap_or(false) || claimed.is_none() {
            return Err(TrialSignupError::Disabled);
        }
        let live: i64 = sqlx::query_scalar(
            "SELECT COUNT(*) FROM trial_accounts t
             WHERE NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = t.user_id)",
        )
        .fetch_one(&mut *tx)
        .await?;
        if live >= MAX_LIVE_TRIAL_ACCOUNTS {
            return Err(TrialSignupError::Full);
        }
        let gate = super::member_gate::read_join_gate(&mut *tx).await?;
        if gate.joins_paused {
            return Err(TrialSignupError::JoinsPaused);
        }
        let allowed: Option<bool> =
            sqlx::query_scalar("SELECT allow_trial FROM invites WHERE code = ?")
                .bind(invite_code)
                .fetch_optional(&mut *tx)
                .await?;
        if allowed != Some(true) {
            return Err(TrialSignupError::InviteUnusable);
        }

        let inserted = sqlx::query(
            "INSERT INTO users (id, username, display_name, password_hash, created_at)
             VALUES (?, ?, ?, NULL, ?)",
        )
        .bind(id)
        .bind(username)
        .bind(display_name)
        .bind(now)
        .execute(&mut *tx)
        .await;
        match inserted {
            Ok(_) => {}
            Err(sqlx::Error::Database(e)) if e.is_unique_violation() => {
                return Err(TrialSignupError::UsernameTaken);
            }
            Err(e) => return Err(e.into()),
        }
        super::read_state::start_caught_up(&mut tx, id, now).await?;
        if spend_invite(&mut tx, invite_code, now).await?.is_none() {
            return Err(TrialSignupError::InviteUnusable);
        }
        record_redemption(&mut tx, invite_code, id, now).await?;
        sqlx::query(
            "INSERT INTO trial_accounts (user_id, created_at, last_seen_at) VALUES (?, ?, ?)",
        )
        .bind(id)
        .bind(now)
        .bind(now)
        .execute(&mut *tx)
        .await?;
        if let Some(key_hash) = signup_key_hash {
            super::trial_signup_retry::keep_signup_key(&mut tx, id, key_hash).await?;
        }
        let policy = super::space::read_join_policy(&mut *tx).await?;
        let new = NewArrival {
            user: id,
            invite: Some(invite_code),
            policy,
            arrival,
            now,
        };
        let held = begin(&mut tx, &marks_key, &gate, new).await?;
        tx.commit().await?;
        if held {
            self.alarms.join_notice.ring();
        }
        Ok(Account {
            id,
            username: username.to_owned(),
            held,
        })
    }

    /// Whether `user_id` is a live trial account.
    pub async fn is_trial_account(&self, user_id: UserId) -> anyhow::Result<bool> {
        let found: Option<i64> =
            sqlx::query_scalar("SELECT 1 FROM trial_accounts WHERE user_id = ?")
                .bind(user_id)
                .fetch_optional(&self.pool)
                .await
                .context("read trial account")?;
        Ok(found.is_some())
    }

    /// Whether `author` has posted in their direct message with `other`.
    pub async fn dm_started_by(&self, author: UserId, other: UserId) -> anyhow::Result<bool> {
        let (user_a, user_b) = super::dms::normalize_pair(author, other);
        let found: Option<i64> = sqlx::query_scalar(
            "SELECT 1 FROM dm_channels d JOIN messages m ON m.channel_id = d.channel_id
             WHERE d.user_a = ? AND d.user_b = ? AND m.author_id = ? AND m.deleted_at IS NULL
             LIMIT 1",
        )
        .bind(user_a)
        .bind(user_b)
        .bind(author)
        .fetch_optional(&self.pool)
        .await
        .context("read dm starter")?;
        Ok(found.is_some())
    }

    /// Whether any live trial account holds `role_id`.
    pub async fn role_has_trial_member(&self, role_id: crate::ids::RoleId) -> anyhow::Result<bool> {
        let found: Option<i64> = sqlx::query_scalar(
            "SELECT 1 FROM member_roles m JOIN trial_accounts t ON t.user_id = m.user_id
             WHERE m.role_id = ? LIMIT 1",
        )
        .bind(role_id)
        .fetch_optional(&self.pool)
        .await
        .context("read trial role holders")?;
        Ok(found.is_some())
    }

    /// Which of `ids` are live trial accounts, in one query for a page of profiles.
    pub async fn trial_accounts_among(&self, ids: &[UserId]) -> anyhow::Result<HashSet<UserId>> {
        if ids.is_empty() {
            return Ok(HashSet::new());
        }
        let mut query =
            sqlx::QueryBuilder::new("SELECT user_id FROM trial_accounts WHERE user_id IN (");
        let mut separated = query.separated(", ");
        for id in ids {
            separated.push_bind(*id);
        }
        separated.push_unseparated(")");
        let rows: Vec<UserId> = query
            .build_query_scalar()
            .fetch_all(&self.pool)
            .await
            .context("read trial accounts")?;
        Ok(rows.into_iter().collect())
    }

    /// Records a visit by a trial account, at most once per [`TRIAL_SEEN_STEP_MS`]; a no-op for anyone else.
    pub async fn touch_trial_account(&self, user_id: UserId, now: i64) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE trial_accounts SET last_seen_at = ?1 WHERE user_id = ?2 AND last_seen_at <= ?3",
        )
        .bind(now)
        .bind(user_id)
        .bind(now - TRIAL_SEEN_STEP_MS)
        .execute(&mut *self.loose_writer().await?)
        .await
        .context("touch trial account")?;
        Ok(())
    }

    /// Trial accounts whose last visit is more than [`TRIAL_IDLE_MS`] before `now`.
    pub async fn idle_trial_accounts(&self, now: i64) -> anyhow::Result<Vec<UserId>> {
        sqlx::query_scalar("SELECT user_id FROM sweepable_trials WHERE last_seen_at < ?")
            .bind(now - TRIAL_IDLE_MS)
            .fetch_all(&self.pool)
            .await
            .context("list idle trial accounts")
    }

    /// Closes `user_id` only if it is still a trial idle past the window at `now`; `false` when it is not.
    pub async fn close_idle_trial_account(
        &self,
        user_id: UserId,
        now: i64,
    ) -> Result<Option<super::ClosedAccount>, super::DeleteAccountError> {
        match self
            .close_account_if_idle(user_id, None, Some(now - TRIAL_IDLE_MS))
            .await
        {
            Ok(closed) => Ok(Some(closed)),
            Err(super::DeleteAccountError::UserNotFound) => Ok(None),
            Err(err) => Err(err),
        }
    }

    /// Gives a trial account a password and makes it a normal account; `false` when it was not a trial.
    pub async fn keep_trial_account(
        &self,
        user_id: UserId,
        password_hash: &str,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let removed = sqlx::query("DELETE FROM trial_accounts WHERE user_id = ?")
            .bind(user_id)
            .execute(&mut *tx)
            .await?
            .rows_affected();
        if removed == 0 {
            return Ok(false);
        }
        sqlx::query("UPDATE users SET password_hash = ? WHERE id = ? AND deleted_at IS NULL")
            .bind(password_hash)
            .bind(user_id)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(true)
    }
}
