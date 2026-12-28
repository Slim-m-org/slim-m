// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who may take over a copied account. The rule itself is the views of migration 0426.

use slimm_discord::ids::Snowflake;
use sqlx::SqliteConnection;

use super::claims::{Claim, claim_person};
use super::{from_column, to_column};
use crate::ids::UserId;
use crate::store::Store;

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

impl Store {
    /// Claims what links already prove and a refusal left waiting, once `user` is no longer in
    /// the way: a member, a copied account, or somebody who was a copied person.
    pub(crate) async fn claim_waiting(&self, user: UserId) -> anyhow::Result<Vec<(UserId, Claim)>> {
        let waiting: Vec<(UserId, i64)> = sqlx::query_as(
            "SELECT DISTINCT d.user_id, p.snowflake FROM discord_people d
               JOIN imported_people p ON p.snowflake = CAST(d.external_id AS INTEGER)
              WHERE d.user_id = ?1 OR p.user_id = ?1
                 OR p.snowflake IN (SELECT snowflake FROM discord_members WHERE user_id = ?1)",
        )
        .bind(user)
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
