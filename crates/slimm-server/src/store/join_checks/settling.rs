// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ending a step, for one account or for everybody, and what an account may know of its own.

use sqlx::SqliteConnection;

use super::{Steps, WAIT_AT_MOST_MS};
use crate::ids::UserId;
use crate::store::{Store, now_ms};

/// The accounts that waited for more than the rules and no longer do.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LetIn(pub Vec<UserId>);

/// What an account may be told about its own waiting. Never that it was recognised.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct OwnStanding {
    pub steps: Steps,
    pub since: i64,
    /// An account is linked and was not in the copied place.
    pub not_found: bool,
    pub code_expires_at: Option<i64>,
}

impl OwnStanding {
    pub fn expires_at(&self) -> Option<i64> {
        self.steps.held().then_some(self.since + WAIT_AT_MOST_MS)
    }
}

pub(super) type StepRow = (bool, bool, bool, bool, bool);

pub(super) fn steps_of((rules, approval, returning, link, email): StepRow) -> Steps {
    Steps {
        rules,
        approval,
        returning,
        link,
        email,
    }
}

pub(super) async fn open_steps(
    conn: &mut SqliteConnection,
    user: UserId,
) -> sqlx::Result<Option<Steps>> {
    let row: Option<StepRow> = sqlx::query_as(
        "SELECT rules_due, approval_due, returning_due, link_due, email_due
           FROM pending_members WHERE user_id = ?",
    )
    .bind(user)
    .fetch_optional(conn)
    .await?;
    Ok(row.map(steps_of))
}

/// Ends the steps set in `ended` for one account. Answers whether that let them in, or `None`
/// when none of them was open.
pub(in crate::store) async fn end_steps(
    conn: &mut SqliteConnection,
    user: UserId,
    ended: Steps,
) -> sqlx::Result<Option<bool>> {
    let Some(open) = open_steps(conn, user).await? else {
        return Ok(None);
    };
    let left = Steps {
        rules: open.rules && !ended.rules,
        approval: open.approval && !ended.approval,
        returning: open.returning && !ended.returning,
        link: open.link && !ended.link,
        email: open.email && !ended.email,
    };
    if left == open {
        return Ok(None);
    }
    if left.any() {
        sqlx::query(
            "UPDATE pending_members SET rules_due = ?, approval_due = ?, returning_due = ?,
                    link_due = ?, email_due = ? WHERE user_id = ?",
        )
        .bind(left.rules)
        .bind(left.approval)
        .bind(left.returning)
        .bind(left.link)
        .bind(left.email)
        .bind(user)
        .execute(conn)
        .await?;
    } else {
        sqlx::query("DELETE FROM pending_members WHERE user_id = ?")
            .bind(user)
            .execute(conn)
            .await?;
    }
    Ok(Some(open.held() && !left.held()))
}

/// [`end_steps`] for everybody who waits, banned people included.
pub(in crate::store) async fn end_for_everybody(
    conn: &mut SqliteConnection,
    ended: Steps,
) -> sqlx::Result<LetIn> {
    let waiting: Vec<UserId> = sqlx::query_scalar(
        "SELECT user_id FROM pending_members
          WHERE rules_due AND ? OR approval_due AND ? OR returning_due AND ?
             OR link_due AND ? OR email_due AND ?",
    )
    .bind(ended.rules)
    .bind(ended.approval)
    .bind(ended.returning)
    .bind(ended.link)
    .bind(ended.email)
    .fetch_all(&mut *conn)
    .await?;
    let mut let_in = Vec::new();
    for user in waiting {
        if end_steps(conn, user, ended).await? == Some(true) && is_live(conn, user).await? {
            let_in.push(user);
        }
    }
    Ok(LetIn(let_in))
}

/// Forgets the Discord or Slack account of somebody who was never let in.
pub(in crate::store) async fn drop_links_of_waiting(
    conn: &mut SqliteConnection,
    user: UserId,
) -> sqlx::Result<()> {
    sqlx::query(
        "DELETE FROM linked_accounts WHERE user_id = ?1 AND provider IN ('discord', 'slack')
            AND EXISTS (SELECT 1 FROM pending_members WHERE user_id = ?1 AND held = 1)",
    )
    .bind(user)
    .execute(conn)
    .await?;
    Ok(())
}

/// Whether the account exists and is not banned.
pub(super) async fn is_live(conn: &mut SqliteConnection, user: UserId) -> sqlx::Result<bool> {
    sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM users u WHERE u.id = ? AND u.deleted_at IS NULL
             AND NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = u.id))",
    )
    .bind(user)
    .fetch_one(conn)
    .await
}

impl Store {
    /// Whether `user` waits for more than the rules, and so is nobody to the others yet.
    pub async fn is_held(&self, user: UserId) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM pending_members WHERE user_id = ? AND held = 1)",
        )
        .bind(user)
        .fetch_one(&self.pool)
        .await?)
    }

    /// [`Self::is_held`] for any of a handful.
    pub(in crate::store) async fn is_any_held(&self, users: &[UserId]) -> anyhow::Result<bool> {
        for user in users {
            if self.is_held(*user).await? {
                return Ok(true);
            }
        }
        Ok(false)
    }

    /// Counts a sign-in as a visit, which keeps the server up, unless `user` only waits.
    pub(in crate::store) async fn visited_by(&self, user: UserId) -> anyhow::Result<()> {
        if !self.is_held(user).await? {
            crate::sleep::visit::known();
        }
        Ok(())
    }

    pub async fn own_join_standing(&self, user: UserId) -> anyhow::Result<OwnStanding> {
        type Row = (bool, bool, bool, bool, bool, i64, bool, Option<i64>);
        let row: Option<Row> = sqlx::query_as(
            "SELECT p.rules_due, p.approval_due, p.returning_due, p.link_due, p.email_due, p.since,
                    EXISTS (SELECT 1 FROM linked_accounts l
                             WHERE l.user_id = p.user_id AND l.provider IN ('discord', 'slack')),
                    (SELECT c.expires_at FROM join_codes c
                      WHERE c.user_id = p.user_id AND c.expires_at > ?2)
               FROM pending_members p WHERE p.user_id = ?1",
        )
        .bind(user)
        .bind(now_ms())
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map_or_else(
            OwnStanding::default,
            |(rules, approval, returning, link, email, since, has_link, code)| OwnStanding {
                steps: steps_of((rules, approval, returning, link, email)),
                since,
                not_found: link && has_link,
                code_expires_at: code.filter(|_| email),
            },
        ))
    }

    /// Ends the step `link` when an account `user` linked was in the copied place and may still
    /// be taken over. Answers like [`end_steps`].
    pub async fn settle_link_step(&self, user: UserId) -> anyhow::Result<Option<bool>> {
        if !self.own_join_standing(user).await?.steps.link {
            return Ok(None);
        }
        let mut tx = self.begin_write().await?;
        let was_there: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM linked_accounts l
                JOIN imported_people p ON p.snowflake =
                     CAST(CASE l.provider WHEN 'discord' THEN l.external_id ELSE l.person END AS INTEGER)
               WHERE l.user_id = ? AND (l.provider = 'discord' OR l.person IS NOT NULL)
                 AND p.is_bot = 0 AND p.is_webhook = 0
                 AND NOT EXISTS (SELECT 1 FROM barred_people b WHERE b.snowflake = p.snowflake))",
        )
        .bind(user)
        .fetch_one(&mut *tx)
        .await?;
        if !was_there {
            return Ok(None);
        }
        let link = Steps {
            link: true,
            ..Steps::default()
        };
        let ended = end_steps(&mut tx, user, link).await?;
        tx.commit().await?;
        Ok(ended)
    }
}
