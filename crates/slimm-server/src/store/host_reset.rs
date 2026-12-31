// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A new password for the owner of a Space, by way of whoever hosts it and once the host knows
//! that it is them (docs/discord-compat/hosted-move.md). The code is an ordinary reset code in the
//! owner's own name.

use sqlx::{Sqlite, SqliteConnection, Transaction};

use super::moderation_audit::{ModerationAction, record_system_moderation_audit};
use super::recovery::insert_reset_code;
use super::totp::forget_factor;
use super::{Store, Turn, now_ms};
use crate::ids::UserId;

const HOUR_MS: i64 = 60 * 60 * 1000;
const DAY_MS: i64 = 24 * HOUR_MS;
/// A device counts as in use this long after it was last heard from.
const IN_USE_MS: i64 = 7 * DAY_MS;
/// How long the owner's devices have to say no.
const WAIT_MS: i64 = DAY_MS;
const STOPPED_MS: i64 = 7 * DAY_MS;
const YES_LASTS_MS: i64 = DAY_MS;
/// Unanswered, it stays open this long and is asked anew after that.
const OPEN_LASTS_MS: i64 = 7 * DAY_MS;
/// How long the owner is told that their second step was turned off.
const TOLD_MS: i64 = 7 * DAY_MS;

/// The question the owner's devices show.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct OwnerResetQuestion {
    pub asked_at: i64,
    pub open_from: i64,
}

/// What the host is told.
#[derive(Debug, PartialEq, Eq)]
pub enum OwnerReset {
    Code {
        code: String,
        expires_at: i64,
    },
    /// `is_new` when the devices have to be told.
    Waits {
        open_from: i64,
        is_new: bool,
    },
    Stopped {
        until: i64,
    },
}

struct Row {
    asked_at: i64,
    open_from: i64,
    is_me: Option<bool>,
    answered_at: Option<i64>,
}

/// Where a question stands at one moment; `None` when it no longer counts.
enum Standing {
    Waits,
    Open,
    Stopped { until: i64 },
}

impl Row {
    fn standing(&self, now: i64) -> Option<Standing> {
        let answered_at = self.answered_at.unwrap_or(self.asked_at);
        match self.is_me {
            Some(false) => {
                let until = answered_at + STOPPED_MS;
                (now < until).then_some(Standing::Stopped { until })
            }
            Some(true) => (now < answered_at + YES_LASTS_MS).then_some(Standing::Open),
            None if now < self.open_from => Some(Standing::Waits),
            None => (now < self.open_from + OPEN_LASTS_MS).then_some(Standing::Open),
        }
    }
}

async fn question(conn: &mut SqliteConnection, owner: UserId) -> Result<Option<Row>, sqlx::Error> {
    sqlx::query_as!(
        Row,
        r#"SELECT asked_at, open_from, is_me AS "is_me: bool", answered_at
           FROM host_owner_reset WHERE user_id = ?"#,
        owner
    )
    .fetch_optional(conn)
    .await
}

async fn has_a_device_in_use(
    conn: &mut SqliteConnection,
    owner: UserId,
    now: i64,
) -> Result<bool, sqlx::Error> {
    let since = now - IN_USE_MS;
    // An app that is open renews its token every few minutes.
    sqlx::query_scalar!(
        r#"SELECT EXISTS (
               SELECT 1 FROM sessions s JOIN refresh_tokens r ON r.session_id = s.id
               WHERE s.user_id = ? AND s.revoked_at IS NULL AND r.issued_at > ?
           ) AS "found!: bool""#,
        owner,
        since
    )
    .fetch_one(conn)
    .await
}

/// Forgets a question that ended with a new password. A no stays.
pub(super) async fn end_owner_reset(
    tx: &mut Transaction<'_, Sqlite>,
    user_id: UserId,
) -> Result<(), sqlx::Error> {
    sqlx::query!(
        "DELETE FROM host_owner_reset WHERE user_id = ? AND is_me IS NOT 0",
        user_id
    )
    .execute(&mut **tx)
    .await?;
    Ok(())
}

impl Store {
    /// The question that waits for an answer of `owner`, if there is one.
    pub async fn owner_reset_question(
        &self,
        owner: UserId,
    ) -> anyhow::Result<Option<OwnerResetQuestion>> {
        let now = now_ms();
        let row = question(&mut *self.pool.acquire().await?, owner).await?;
        let row = row.filter(|row| row.is_me.is_none() && row.standing(now).is_some());
        Ok(row.map(|row| OwnerResetQuestion {
            asked_at: row.asked_at,
            open_from: row.open_from,
        }))
    }

    /// A reset code for `owner`, or why there is none yet. `turn` is the one they were found to
    /// be the owner in.
    pub async fn reset_owner(
        &self,
        Turn { mut tx, .. }: Turn,
        owner: UserId,
    ) -> anyhow::Result<OwnerReset> {
        let now = now_ms();
        let row = question(&mut tx, owner).await?;
        let standing = row.as_ref().and_then(|row| row.standing(now));
        match (standing, row) {
            (Some(Standing::Stopped { until }), _) => return Ok(OwnerReset::Stopped { until }),
            (Some(Standing::Waits), Some(row)) => {
                let open_from = row.open_from;
                return Ok(OwnerReset::Waits {
                    open_from,
                    is_new: false,
                });
            }
            (None, _) if has_a_device_in_use(&mut tx, owner, now).await? => {
                let open_from = now + WAIT_MS;
                sqlx::query!(
                    "INSERT OR REPLACE INTO host_owner_reset (id, user_id, asked_at, open_from)
                     VALUES (1, ?, ?, ?)",
                    owner,
                    now,
                    open_from
                )
                .execute(&mut *tx)
                .await?;
                tx.commit().await?;
                return Ok(OwnerReset::Waits {
                    open_from,
                    is_new: true,
                });
            }
            _ => {}
        }
        let (code, expires_at) = insert_reset_code(&mut tx, owner, owner, now).await?;
        let action = ModerationAction::HostResetCode;
        record_system_moderation_audit(&mut tx, owner, action, now).await?;
        tx.commit().await?;
        Ok(OwnerReset::Code { code, expires_at })
    }

    /// The owner's answer; `false` when nothing waits for one. A no also ends a code that was
    /// handed out and not used.
    pub async fn answer_owner_reset(&self, owner: UserId, is_me: bool) -> anyhow::Result<bool> {
        let now = now_ms();
        let mut tx = self.begin_write().await?;
        let row = question(&mut tx, owner).await?;
        if row.is_none_or(|row| row.is_me.is_some() || row.standing(now).is_none()) {
            return Ok(false);
        }
        sqlx::query!(
            "UPDATE host_owner_reset SET is_me = ?, answered_at = ? WHERE user_id = ?",
            is_me,
            now,
            owner
        )
        .execute(&mut *tx)
        .await?;
        if !is_me {
            sqlx::query!(
                "UPDATE password_reset_codes SET used_at = ?1
                 WHERE user_id = ?2 AND issued_by = ?2 AND used_at IS NULL",
                now,
                owner
            )
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(true)
    }

    /// Turns the second step of `owner` off; `false` when it was off. Their devices stay signed
    /// in, so that they can be told.
    pub async fn end_second_step_of_owner(
        &self,
        Turn { mut tx, .. }: Turn,
        owner: UserId,
    ) -> anyhow::Result<bool> {
        if !forget_factor(&mut tx, owner).await? {
            return Ok(false);
        }
        let action = ModerationAction::HostSecondStepOff;
        record_system_moderation_audit(&mut tx, owner, action, now_ms()).await?;
        tx.commit().await?;
        Ok(true)
    }

    /// Whether the host turned the second step of `owner` off lately and it still is.
    pub async fn lost_second_step(&self, owner: UserId) -> anyhow::Result<bool> {
        let action = ModerationAction::HostSecondStepOff.as_str();
        let since = now_ms() - TOLD_MS;
        let is_told = sqlx::query_scalar!(
            r#"SELECT EXISTS (
                   SELECT 1 FROM moderation_audit_log
                   WHERE subject_id = ? AND action = ? AND created_at > ?
               ) AS "found!: bool""#,
            owner,
            action,
            since
        )
        .fetch_one(&self.pool)
        .await?;
        Ok(is_told && !self.totp_status(owner).await?.enabled)
    }
}
