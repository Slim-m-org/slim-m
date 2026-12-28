// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the owner of a copied server wants to know first: who helped them there, and which bots.

use crate::store::Store;

/// Kicking, banning, managing channels, the server, messages, roles or members, or all of it.
const POWERS: i64 = 0x2 | 0x4 | 0x8 | 0x10 | 0x20 | 0x2000 | 0x1000_0000 | 0x100_0000_0000;
const AT_MOST: i64 = 50;

impl Store {
    /// People who may do more than others on Discord and have no account here yet, each with one
    /// such role, the highest first.
    pub(crate) async fn helpers_to_invite(&self) -> anyhow::Result<Vec<(String, String)>> {
        let rows: Vec<(String, String, i64)> = sqlx::query_as(
            "SELECT COALESCE(p.nickname, p.display_name), json_extract(o.raw, '$.name'),
                    MAX(CAST(json_extract(o.raw, '$.position') AS INTEGER))
               FROM imported_people p, json_each(p.roles) r
               JOIN discord_objects o ON o.kind = 'role' AND o.snowflake = CAST(r.value AS INTEGER)
              WHERE p.is_bot = 0 AND p.is_webhook = 0 AND p.joined_at IS NOT NULL
                AND CAST(json_extract(o.raw, '$.permissions') AS INTEGER) & ?1 != 0
                AND NOT EXISTS (SELECT 1 FROM imported_people_claims c WHERE c.imported_id = p.user_id)
              GROUP BY p.user_id ORDER BY 3 DESC, p.snowflake LIMIT ?2",
        )
        .bind(POWERS)
        .bind(AT_MOST)
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows.map(|(name, role, _)| (name, role)).collect())
    }

    /// The bots that were members of the copied server.
    pub(crate) async fn bots_on_discord(&self) -> anyhow::Result<Vec<String>> {
        let rows = sqlx::query_scalar(
            "SELECT display_name FROM imported_people
              WHERE is_bot = 1 AND is_webhook = 0 AND joined_at IS NOT NULL
              ORDER BY display_name LIMIT ?",
        )
        .bind(AT_MOST)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows)
    }
}
