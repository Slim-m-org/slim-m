// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may take over a copied account. The rule itself is the views of migration 0426.

use slimm_discord::ids::Snowflake;
use sqlx::SqliteConnection;
use uuid::Uuid;

use super::claims::{Claim, claim_person};
use super::{from_column, to_column};
use crate::arrange::Arrange as _;
use crate::ids::UserId;
use crate::store::Store;
use crate::store::slack_link::SlackIdentity;

pub(super) async fn may_take_over(
    conn: &mut SqliteConnection,
    member: UserId,
    id: Snowflake,
) -> sqlx::Result<bool> {
    sqlx::query_scalar(
        "SELECT NOT EXISTS (SELECT 1 FROM barred_members WHERE user_id = ?)
            AND NOT EXISTS (SELECT 1 FROM barred_people WHERE snowflake = ?)",
    )
    .bind(member)
    .bind(to_column(id))
    .fetch_one(conn)
    .await
}

/// Whom a banned account was or linked, read before its links and claims go; nobody without a ban.
pub(crate) async fn covered_by_ban(
    conn: &mut SqliteConnection,
    user: UserId,
) -> anyhow::Result<Vec<i64>> {
    let banned: bool = sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM space_removals WHERE user_id = ? AND may_return = 0)",
    )
    .bind(user)
    .fetch_one(&mut *conn)
    .await?;
    if !banned {
        return Ok(Vec::new());
    }
    let mut people: Vec<i64> = sqlx::query_scalar(
        "SELECT CAST(external_id AS INTEGER) FROM linked_accounts WHERE user_id = ?1 AND provider = 'discord'
         UNION SELECT CAST(person AS INTEGER) FROM linked_accounts WHERE user_id = ?1 AND person IS NOT NULL
         UNION SELECT CAST(external_id AS INTEGER) FROM join_dropped_links WHERE user_id = ?1 AND provider = 'discord'
         UNION SELECT CAST(person AS INTEGER) FROM join_dropped_links WHERE user_id = ?1 AND person IS NOT NULL
         UNION SELECT snowflake FROM discord_members WHERE user_id = ?1
         UNION SELECT snowflake FROM discord_vouched WHERE user_id = ?1",
    )
    .bind(user)
    .fetch_all(&mut *conn)
    .await?;
    let claimed: Vec<Uuid> =
        sqlx::query_scalar("SELECT imported_id FROM imported_people_claims WHERE user_id = ?")
            .bind(user)
            .fetch_all(&mut *conn)
            .await?;
    people.extend(
        claimed
            .into_iter()
            .filter_map(Snowflake::from_uuid)
            .map(to_column),
    );
    people.extend(unconfirmed_slack_copies(conn, user).await?);
    Ok(people)
}

/// Writes down that the ban of `user` covers `people` ([`covered_by_ban`]). The rows bar them only
/// while the ban stands.
pub(crate) async fn remember_ban(
    conn: &mut SqliteConnection,
    user: UserId,
    people: &[i64],
) -> sqlx::Result<()> {
    if people.is_empty() {
        return Ok(());
    }
    for person in people {
        sqlx::query("INSERT OR IGNORE INTO ban_covered_people (snowflake, user_id) VALUES (?, ?)")
            .bind(person)
            .bind(user)
            .execute(&mut *conn)
            .await?;
        // A row left by a deleted account whose ban was lifted makes way.
        sqlx::query(
            "INSERT INTO discord_members (snowflake, user_id) VALUES (?, ?)
             ON CONFLICT (snowflake) DO UPDATE SET user_id = excluded.user_id
              WHERE discord_members.user_id IN (SELECT id FROM users WHERE deleted_at IS NOT NULL)
                AND discord_members.user_id NOT IN (SELECT user_id FROM space_removals)",
        )
        .bind(person)
        .bind(user)
        .execute(&mut *conn)
        .await?;
    }
    // A deleted account is kept out of no channel.
    sqlx::query("UPDATE discord_members SET held_back = '[]' WHERE user_id = ?")
        .bind(user)
        .execute(conn)
        .await?;
    Ok(())
}

/// Deletes what [`remember_ban`] wrote for a deleted account whose ban is lifted, and answers whom
/// it covered: somebody may wait for what they wrote. An account that is still there keeps its own.
/// Whom another ban still covers goes on standing for that account.
pub(crate) async fn forget_ban(
    conn: &mut SqliteConnection,
    user: UserId,
) -> sqlx::Result<Vec<i64>> {
    let mut people: Vec<i64> = sqlx::query_scalar(
        "DELETE FROM ban_covered_people WHERE user_id = ?1
            AND EXISTS (SELECT 1 FROM users WHERE id = ?1 AND deleted_at IS NOT NULL)
         RETURNING snowflake",
    )
    .bind(user)
    .fetch_all(&mut *conn)
    .await?;
    let stood_for: Vec<i64> = sqlx::query_scalar(
        "DELETE FROM discord_members WHERE user_id = ?1
            AND EXISTS (SELECT 1 FROM users WHERE id = ?1 AND deleted_at IS NOT NULL)
         RETURNING snowflake",
    )
    .bind(user)
    .fetch_all(&mut *conn)
    .await?;
    for person in &stood_for {
        sqlx::query(
            "INSERT OR IGNORE INTO discord_members (snowflake, user_id)
             SELECT b.snowflake, b.user_id FROM ban_covered_people b
               JOIN space_removals r ON r.user_id = b.user_id
              WHERE b.snowflake = ?",
        )
        .bind(person)
        .execute(&mut *conn)
        .await?;
    }
    people.extend(stood_for);
    people.arrange();
    people.dedup();
    Ok(people)
}

/// A Slack link that no copy has confirmed names a person only together with their workspace.
async fn unconfirmed_slack_copies(
    conn: &mut SqliteConnection,
    user: UserId,
) -> anyhow::Result<Vec<i64>> {
    let linked: Vec<String> = sqlx::query_scalar(
        "SELECT external_id FROM linked_accounts WHERE user_id = ?1 AND provider = 'slack' AND person IS NULL
         UNION SELECT external_id FROM join_dropped_links WHERE user_id = ?1 AND provider = 'slack' AND person IS NULL",
    )
    .bind(user)
    .fetch_all(&mut *conn)
    .await?;
    let mut copies = Vec::new();
    for linked in linked {
        let SlackIdentity { workspace, person } = linked.parse()?;
        let found: Option<i64> = sqlx::query_scalar(
            "SELECT snowflake FROM imported_people
              WHERE snowflake = ?1 AND origin = 'slack'
                AND (workspace IN (0, ?2)
                     OR workspace IS NULL AND EXISTS (SELECT 1 FROM json_each(guilds) WHERE value = ?2))",
        )
        .bind(person as i64)
        .bind(workspace as i64)
        .fetch_optional(&mut *conn)
        .await?;
        copies.extend(found);
    }
    Ok(copies)
}

impl Store {
    /// Claims what links already prove and a refusal left waiting, once `user` is no longer in
    /// the way: a member, a copied account, or somebody who was a copied person. `people` are those
    /// whom a ban just lifted no longer covers.
    pub(crate) async fn claim_waiting(
        &self,
        user: UserId,
        people: &[i64],
    ) -> anyhow::Result<Vec<(UserId, Claim)>> {
        let waiting: Vec<(UserId, i64)> = sqlx::query_as(
            "SELECT DISTINCT d.user_id, p.snowflake FROM discord_people d
               JOIN imported_people p ON p.snowflake = CAST(d.external_id AS INTEGER)
              WHERE d.user_id = ?1 OR p.user_id = ?1
                 OR p.snowflake IN (SELECT snowflake FROM discord_members WHERE user_id = ?1
                                    UNION SELECT value FROM json_each(?2))",
        )
        .bind(user)
        .bind(serde_json::to_string(people)?)
        .fetch_all(&self.pool)
        .await?;
        let mut claims = Vec::new();
        if waiting.is_empty() {
            return Ok(claims);
        }
        let key = self.discord_key().await?;
        for (member, id) in waiting {
            let mut tx = self.begin_write().await?;
            let claim = claim_person(&mut tx, &key, (member, from_column(id))).await?;
            tx.commit().await?;
            claims.extend(claim.map(|claim| (member, claim)));
        }
        Ok(claims)
    }
}
