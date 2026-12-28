// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copied people whose words are here, for a search of what they wrote.

use sqlx::QueryBuilder;

use crate::ids::UserId;
use crate::store::Store;

/// Without an account here, and with something to find.
const FINDABLE: &str = "u.deleted_at IS NULL AND u.is_webhook = 1 AND p.is_webhook = 0
    AND NOT EXISTS (SELECT 1 FROM imported_people_claims c WHERE c.imported_id = p.user_id)
    AND EXISTS (SELECT 1 FROM messages m WHERE m.author_id = p.user_id AND m.deleted_at IS NULL)";

#[derive(sqlx::FromRow)]
pub(crate) struct Findable {
    pub id: UserId,
    pub display_name: String,
    pub username: String,
    pub is_bot: bool,
    pub is_banned: bool,
}

impl Store {
    pub(crate) async fn findable_imported_people(&self) -> anyhow::Result<Vec<Findable>> {
        let sql = format!(
            "SELECT u.id, u.display_name, u.username, p.is_bot,
                    EXISTS (SELECT 1 FROM barred_people b WHERE b.snowflake = p.snowflake) AS is_banned
               FROM imported_people p JOIN users u ON u.id = p.user_id WHERE {FINDABLE}"
        );
        Ok(sqlx::query_as(sqlx::AssertSqlSafe(sql))
            .fetch_all(&self.pool)
            .await?)
    }

    /// Those of `people` who can still be found, in the same order. Somebody may have been
    /// erased or have claimed their account since the names were read.
    pub(crate) async fn still_findable(&self, people: &[UserId]) -> anyhow::Result<Vec<UserId>> {
        let mut query = QueryBuilder::new(format!(
            "SELECT p.user_id FROM imported_people p JOIN users u ON u.id = p.user_id
              WHERE {FINDABLE} AND p.user_id IN ("
        ));
        let mut ids = query.separated(", ");
        for id in people {
            ids.push_bind(*id);
        }
        query.push(")");
        let known: Vec<UserId> = query.build_query_scalar().fetch_all(&self.pool).await?;
        let mut people = people.to_vec();
        people.retain(|id| known.contains(id));
        Ok(people)
    }
}
