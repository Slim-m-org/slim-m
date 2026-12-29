// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ending a step, for one account or for everybody, and what an account may know of its own.

use std::collections::HashSet;

use sqlx::SqliteConnection;

use super::{CLOCK_FROM, Steps, WAIT_AT_MOST_MS, dropped_links};
use crate::ids::UserId;
use crate::store::{MAX_IDS_PER_QUERY, Store, now_ms};

/// The accounts that waited for more than the rules and no longer do.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct LetIn(pub Vec<UserId>);

/// What an account may be told about its own waiting. Never that it was recognised.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct OwnStanding {
    pub steps: Steps,
    pub since: i64,
    /// When the account is deleted if nobody lets them in.
    pub expires_at: Option<i64>,
    /// An account is linked and does not count.
    pub not_found: bool,
    pub code_expires_at: Option<i64>,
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
/// when none of them was open. A link that no longer counts opens its step again instead of
/// letting them in.
pub(in crate::store) async fn end_steps(
    conn: &mut SqliteConnection,
    user: UserId,
    ended: Steps,
) -> sqlx::Result<Option<bool>> {
    let Some(open) = open_steps(conn, user).await? else {
        return Ok(None);
    };
    let mut left = Steps {
        rules: open.rules && !ended.rules,
        approval: open.approval && !ended.approval,
        returning: open.returning && !ended.returning,
        link: open.link && !ended.link,
        email: open.email && !ended.email,
    };
    if left == open {
        return Ok(None);
    }
    if open.held() && !left.held() && !ended.link && !is_link_good(conn, user).await? {
        left.link = true;
    }
    if left.any() {
        sqlx::query(
            "UPDATE pending_members SET rules_due = ?, approval_due = ?, returning_due = ?,
                    link_due = ?, email_due = ?, link_passed = link_passed AND NOT ?
              WHERE user_id = ?",
        )
        .bind(left.rules)
        .bind(left.approval)
        .bind(left.returning)
        .bind(left.link)
        .bind(left.email)
        .bind(left.link || ended.link)
        .bind(user)
        .execute(&mut *conn)
        .await?;
    } else {
        sqlx::query("DELETE FROM pending_members WHERE user_id = ?")
            .bind(user)
            .execute(&mut *conn)
            .await?;
    }
    let is_let_in = open.held() && !left.held();
    if is_let_in || !left.any() {
        sqlx::query("UPDATE users SET let_in_at = ? WHERE id = ?")
            .bind(now_ms())
            .bind(user)
            .execute(&mut *conn)
            .await?;
        dropped_links::forget_of_member(conn, user).await?;
    }
    Ok(Some(is_let_in))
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
    if ended.link {
        sqlx::query("UPDATE pending_members SET link_passed = 0 WHERE link_passed = 1")
            .execute(&mut *conn)
            .await?;
    }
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

/// The copied people whom `?1` proved to be with a link, who are nobody's proof yet and may still
/// be taken over.
const KNOWN_BY_LINK: &str = "SELECT p.snowflake FROM linked_accounts l
      JOIN imported_people p ON p.snowflake =
           CAST(CASE l.provider WHEN 'discord' THEN l.external_id ELSE l.person END AS INTEGER)
     WHERE l.user_id = ?1 AND (l.provider = 'discord' OR l.person IS NOT NULL)
       AND p.is_bot = 0 AND p.is_webhook = 0
       AND NOT EXISTS (SELECT 1 FROM barred_people b WHERE b.snowflake = p.snowflake)
       AND NOT EXISTS (SELECT 1 FROM join_people j
                        WHERE j.snowflake = p.snowflake AND j.user_id != ?1)";

async fn is_known(conn: &mut SqliteConnection, user: UserId) -> sqlx::Result<bool> {
    sqlx::query_scalar(sqlx::AssertSqlSafe(format!(
        "SELECT EXISTS ({KNOWN_BY_LINK})"
    )))
    .bind(user)
    .fetch_one(conn)
    .await
}

/// Keeps whom `user` proved to be, so that nobody else comes in as the same person.
async fn keep_known(conn: &mut SqliteConnection, user: UserId) -> sqlx::Result<()> {
    sqlx::query(sqlx::AssertSqlSafe(format!(
        "INSERT OR IGNORE INTO join_people (snowflake, user_id)
         SELECT snowflake, ?1 FROM ({KNOWN_BY_LINK})"
    )))
    .bind(user)
    .execute(conn)
    .await?;
    Ok(())
}

/// Whether a link that ended the step `link` still counts; true for an account that never had to.
async fn is_link_good(conn: &mut SqliteConnection, user: UserId) -> sqlx::Result<bool> {
    let has_passed: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM pending_members WHERE user_id = ? AND link_passed = 1)",
    )
    .bind(user)
    .fetch_one(&mut *conn)
    .await?;
    Ok(!has_passed || is_known(conn, user).await?)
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

    /// Those of `people` whom [`Self::is_held`] is true for.
    pub async fn held_among(&self, people: &[UserId]) -> anyhow::Result<HashSet<UserId>> {
        let mut held = HashSet::new();
        for chunk in people.chunks(MAX_IDS_PER_QUERY) {
            let mut query = sqlx::QueryBuilder::new(
                "SELECT user_id FROM pending_members WHERE held = 1 AND user_id IN (",
            );
            let mut list = query.separated(", ");
            for user in chunk {
                list.push_bind(*user);
            }
            query.push(")");
            let rows: Vec<UserId> = query.build_query_scalar().fetch_all(&self.pool).await?;
            held.extend(rows);
        }
        Ok(held)
    }

    /// Those of `people` who wait, or were let in at `since` or later.
    pub async fn held_or_let_in_since(
        &self,
        people: &[UserId],
        since: i64,
    ) -> anyhow::Result<HashSet<UserId>> {
        let mut found = self.held_among(people).await?;
        for chunk in people.chunks(MAX_IDS_PER_QUERY) {
            let mut query = sqlx::QueryBuilder::new("SELECT id FROM users WHERE let_in_at >= ");
            query.push_bind(since).push(" AND id IN (");
            let mut list = query.separated(", ");
            for user in chunk {
                list.push_bind(*user);
            }
            query.push(")");
            let rows: Vec<UserId> = query.build_query_scalar().fetch_all(&self.pool).await?;
            found.extend(rows);
        }
        Ok(found)
    }

    /// Counts a sign-in as a visit, which keeps the server up, unless `user` only waits.
    pub(in crate::store) async fn visited_by(&self, user: UserId) -> anyhow::Result<()> {
        if !self.is_held(user).await? {
            crate::sleep::visit::known();
        }
        Ok(())
    }

    pub async fn own_join_standing(&self, user: UserId) -> anyhow::Result<OwnStanding> {
        type Row = (
            bool,
            bool,
            bool,
            bool,
            bool,
            i64,
            Option<i64>,
            bool,
            Option<i64>,
        );
        let row: Option<Row> = sqlx::query_as(sqlx::AssertSqlSafe(format!(
            "SELECT p.rules_due, p.approval_due, p.returning_due, p.link_due, p.email_due, p.since,
                    {CLOCK_FROM} + ?3,
                    EXISTS (SELECT 1 FROM linked_accounts l
                             WHERE l.user_id = p.user_id AND l.provider IN ('discord', 'slack')),
                    (SELECT c.expires_at FROM join_codes c
                      WHERE c.user_id = p.user_id AND c.expires_at > ?2)
               FROM pending_members p WHERE p.user_id = ?1"
        )))
        .bind(user)
        .bind(now_ms())
        .bind(WAIT_AT_MOST_MS)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map_or_else(
            OwnStanding::default,
            |(rules, approval, returning, link, email, since, ends, has_link, code)| {
                let steps = steps_of((rules, approval, returning, link, email));
                OwnStanding {
                    steps,
                    since,
                    expires_at: ends.filter(|_| steps.held()),
                    not_found: link && has_link,
                    code_expires_at: code.filter(|_| email),
                }
            },
        ))
    }

    /// Looks at what `user` linked: a copied person nobody else came in with ends the step `link`,
    /// and losing the one that ended it opens the step again. Answers like [`end_steps`].
    pub async fn settle_link_step(&self, user: UserId) -> anyhow::Result<Option<bool>> {
        let mut tx = self.begin_write().await?;
        let row: Option<(bool, bool)> = sqlx::query_as(
            "SELECT link_due, link_passed FROM pending_members WHERE user_id = ? AND held = 1",
        )
        .bind(user)
        .fetch_optional(&mut *tx)
        .await?;
        let settled = match (row, is_known(&mut tx, user).await?) {
            (Some((true, _)), true) => {
                keep_known(&mut tx, user).await?;
                let link = Steps {
                    link: true,
                    ..Steps::default()
                };
                let ended = end_steps(&mut tx, user, link).await?;
                sqlx::query("UPDATE pending_members SET link_passed = 1 WHERE user_id = ?")
                    .bind(user)
                    .execute(&mut *tx)
                    .await?;
                ended
            }
            (Some((_, true)), true) => {
                keep_known(&mut tx, user).await?;
                None
            }
            (Some((_, true)), false) => {
                sqlx::query(
                    "UPDATE pending_members SET link_due = 1, link_passed = 0 WHERE user_id = ?",
                )
                .bind(user)
                .execute(&mut *tx)
                .await?;
                sqlx::query("DELETE FROM join_people WHERE user_id = ?")
                    .bind(user)
                    .execute(&mut *tx)
                    .await?;
                Some(false)
            }
            _ => None,
        };
        tx.commit().await?;
        Ok(settled)
    }
}
