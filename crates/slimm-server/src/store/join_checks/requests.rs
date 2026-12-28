// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who waits, for the people who let them in, and the two answers they can give.

use super::settling::{StepRow, end_steps, is_live, steps_of};
use super::{CLOCK_FROM, Steps, WAIT_AT_MOST_MS};
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::store::account_deletion::{CloseAudit, OnlyIf};
use crate::store::discord_import::POWERS;
use crate::store::moderation_audit::{ModerationAction, ModerationAudit, record_moderation_audit};
use crate::store::{ClosedAccount, DeleteAccountError, Store, Turn, now_ms};

/// Why somebody waits, as a moderator is told.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum JoinReason {
    Approval,
    /// May be somebody who was banned. Never says who, nor what matched.
    Returning,
    Link,
    NotFound,
    Email,
}

impl JoinReason {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Approval => "approval",
            Self::Returning => "returning",
            Self::Link => "link",
            Self::NotFound => "not_found",
            Self::Email => "email",
        }
    }

    fn all_of(steps: Steps, has_link: bool) -> Vec<Self> {
        let link = match has_link {
            true => Self::NotFound,
            false => Self::Link,
        };
        [
            (steps.returning, Self::Returning),
            (steps.approval, Self::Approval),
            (steps.link, link),
            (steps.email, Self::Email),
        ]
        .into_iter()
        .filter_map(|(is_open, reason)| is_open.then_some(reason))
        .collect()
    }
}

#[derive(Debug, Clone)]
pub struct JoinRequest {
    pub user_id: UserId,
    pub username: String,
    pub display_name: String,
    pub since: i64,
    /// `None` until somebody has saved the join settings.
    pub expires_at: Option<i64>,
    pub reasons: Vec<JoinReason>,
    pub is_trial: bool,
    pub invited_by: Option<String>,
}

/// A role over others or over the Space, held by somebody who waits.
#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct PowerRole {
    pub user_id: UserId,
    pub name: String,
    pub position: i64,
    pub permissions: Permissions,
}

/// What turning somebody down came to.
#[derive(Debug)]
pub enum Declined {
    Closed(ClosedAccount),
    /// Somebody else let them in first.
    AlreadyIn,
    /// The account is gone, or banned.
    Gone,
}

/// The accounts a request is about: those who wait for more than the rules and are not banned.
pub(super) const WAITING: &str = "FROM pending_members p JOIN users u ON u.id = p.user_id
     WHERE p.held = 1 AND u.deleted_at IS NULL
       AND NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = p.user_id)";

#[derive(sqlx::FromRow)]
struct Row {
    user_id: UserId,
    username: String,
    display_name: String,
    since: i64,
    expires_at: Option<i64>,
    #[sqlx(flatten)]
    steps: Due,
    has_link: bool,
    is_trial: bool,
    invited_by: Option<String>,
}

#[derive(sqlx::FromRow)]
struct Due {
    rules_due: bool,
    approval_due: bool,
    returning_due: bool,
    link_due: bool,
    email_due: bool,
}

impl From<Row> for JoinRequest {
    fn from(row: Row) -> Self {
        let due = row.steps;
        let open: StepRow = (
            due.rules_due,
            due.approval_due,
            due.returning_due,
            due.link_due,
            due.email_due,
        );
        Self {
            user_id: row.user_id,
            username: row.username,
            display_name: row.display_name,
            since: row.since,
            expires_at: row.expires_at,
            reasons: JoinReason::all_of(steps_of(open), row.has_link),
            is_trial: row.is_trial,
            invited_by: row.invited_by,
        }
    }
}

impl Store {
    /// Up to `limit` people who wait, longest first, after the one named by `after`.
    pub async fn join_requests(
        &self,
        after: Option<(i64, UserId)>,
        limit: i64,
    ) -> anyhow::Result<Vec<JoinRequest>> {
        let (since, last) = after.unwrap_or((i64::MIN, UserId(uuid::Uuid::nil())));
        let rows: Vec<Row> = sqlx::query_as(sqlx::AssertSqlSafe(format!(
            "SELECT p.user_id, u.username, u.display_name, p.since, {CLOCK_FROM} + ? AS expires_at,
                    p.rules_due, p.approval_due, p.returning_due, p.link_due, p.email_due,
                    EXISTS (SELECT 1 FROM linked_accounts l WHERE l.user_id = p.user_id
                               AND l.provider IN ('discord', 'slack')) AS has_link,
                    EXISTS (SELECT 1 FROM trial_accounts t WHERE t.user_id = p.user_id) AS is_trial,
                    (SELECT m.display_name FROM invite_redemptions d
                       JOIN invites i ON i.code = d.code JOIN users m ON m.id = i.created_by
                      WHERE d.user_id = p.user_id AND m.deleted_at IS NULL
                      ORDER BY d.redeemed_at LIMIT 1) AS invited_by
             {WAITING} AND (p.since, p.user_id) > (?, ?)
             ORDER BY p.since, p.user_id LIMIT ?"
        )))
        .bind(WAIT_AT_MOST_MS)
        .bind(since)
        .bind(last)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows.into_iter().map(JoinRequest::from).collect())
    }

    /// The roles of `people` that let somebody manage or moderate, highest first. An invite
    /// gives its role at once, so somebody who waits holds it already.
    pub async fn power_roles_of(&self, people: &[UserId]) -> anyhow::Result<Vec<PowerRole>> {
        let mut query = sqlx::QueryBuilder::new(
            "SELECT m.user_id, r.name, r.position, r.permissions
               FROM member_roles m JOIN roles r ON r.id = m.role_id
              WHERE r.permissions & ",
        );
        query
            .push_bind(POWERS.bits())
            .push(" != 0 AND m.user_id IN (");
        let mut list = query.separated(", ");
        for user in people {
            list.push_bind(*user);
        }
        query.push(") ORDER BY r.position DESC");
        Ok(query.build_query_as().fetch_all(&self.pool).await?)
    }

    pub async fn join_request_count(&self) -> anyhow::Result<i64> {
        Ok(
            sqlx::query_scalar(sqlx::AssertSqlSafe(format!("SELECT COUNT(*) {WAITING}")))
                .fetch_one(&self.pool)
                .await?,
        )
    }

    /// Lets `user` in as far as others decide it: only the rules may stay open. `Some(true)` when
    /// this did it, `Some(false)` when they were in already, `None` for an account that is gone.
    pub async fn accept_join_request(
        &self,
        turn: Turn,
        user: UserId,
        by: UserId,
    ) -> anyhow::Result<Option<bool>> {
        let Turn { mut tx, .. } = turn;
        if !is_live(&mut tx, user).await? {
            return Ok(None);
        }
        let all_but_rules = Steps {
            rules: false,
            approval: true,
            returning: true,
            link: true,
            email: true,
        };
        let let_in = end_steps(&mut tx, user, all_but_rules).await? == Some(true);
        if let_in {
            record_moderation_audit(
                &mut tx,
                ModerationAudit {
                    actor_id: by,
                    subject_id: user,
                    action: ModerationAction::JoinAccept,
                    reason: None,
                    until: None,
                    created_at: now_ms(),
                },
            )
            .await?;
        }
        tx.commit().await?;
        Ok(Some(let_in))
    }

    /// Turns `user` down: the account is deleted, and nothing they linked is held against them.
    /// Ask for [`Store::discord_key`] before the turn: its first use is a write.
    pub async fn decline_join_request(
        &self,
        turn: Turn,
        user: UserId,
        by: UserId,
        reason: Option<&str>,
    ) -> Result<Declined, DeleteAccountError> {
        let audit = CloseAudit {
            by,
            action: ModerationAction::JoinDecline,
            reason,
        };
        match self
            .close_account_in(turn, user, Some(audit), OnlyIf::HeldSince(i64::MAX))
            .await
        {
            Ok(closed) => Ok(Declined::Closed(closed)),
            Err(DeleteAccountError::UserNotFound) => {
                let mut conn = self.pool.acquire().await?;
                Ok(match is_live(&mut conn, user).await? {
                    true => Declined::AlreadyIn,
                    false => Declined::Gone,
                })
            }
            Err(err) => Err(err),
        }
    }

    /// Who waited for longer than [`WAIT_AT_MOST_MS`] at `now`.
    pub async fn overdue_join_requests(&self, now: i64) -> anyhow::Result<Vec<UserId>> {
        Ok(sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
            "SELECT p.user_id {WAITING} AND {CLOCK_FROM} <= ?"
        )))
        .bind(now - WAIT_AT_MOST_MS)
        .fetch_all(&self.pool)
        .await?)
    }

    /// Closes `user` only if they still wait and have for too long at `now`. Ask only for those
    /// [`Store::overdue_join_requests`] names: it knows when the time began to run.
    pub async fn close_overdue_join_request(
        &self,
        user: UserId,
        now: i64,
    ) -> Result<Option<ClosedAccount>, DeleteAccountError> {
        self.discord_key().await?;
        let turn = self.turn().await?;
        let overdue = OnlyIf::HeldSince(now - WAIT_AT_MOST_MS);
        match self.close_account_in(turn, user, None, overdue).await {
            Ok(closed) => Ok(Some(closed)),
            Err(DeleteAccountError::UserNotFound) => Ok(None),
            Err(err) => Err(err),
        }
    }

    /// When the first of what [`Store::sweep_join_marks`] deletes is past its time, and the first
    /// waiting account. Codes and counts go along with the next sweep.
    pub(in crate::store) async fn next_join_expiry(
        &self,
    ) -> anyhow::Result<(Option<i64>, Option<i64>)> {
        Ok(sqlx::query_as(sqlx::AssertSqlSafe(format!(
            "SELECT (SELECT MIN(at) + ?1 FROM
                        (SELECT MIN(COALESCE(banned_at, seen_at)) AS at FROM join_marks
                         UNION ALL
                         SELECT MIN(r.removed_at) FROM join_addresses a
                           JOIN users u ON u.id = a.user_id AND u.deleted_at IS NOT NULL
                           JOIN space_removals r ON r.user_id = a.user_id
                         UNION ALL
                         SELECT MIN(d.dropped_at) FROM join_dropped_links d
                          WHERE NOT EXISTS (SELECT 1 FROM space_removals r
                                             WHERE r.user_id = d.user_id))),
                    (SELECT MIN({CLOCK_FROM}) + ?1 {WAITING})"
        )))
        .bind(WAIT_AT_MOST_MS)
        .fetch_one(&self.pool)
        .await?)
    }
}
