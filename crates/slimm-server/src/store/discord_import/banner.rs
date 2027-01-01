// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which server's banner the Space is about, and what became of it.

use slimm_discord::ids::Snowflake;

use super::to_column;
use crate::discord::import::banner::Mark;
use crate::store::Store;

const MARK: &str = "space_banner";

impl Store {
    /// The first server whose name and picture were taken, with the hash of its banner. A copy
    /// that stopped before people were read does not tell, unless it can still go on.
    pub(crate) async fn first_discord_identity(
        &self,
    ) -> anyhow::Result<Option<(Snowflake, Option<String>)>> {
        let row: Option<(i64, Option<String>)> = sqlx::query_as(
            "SELECT i.guild_id, json_extract(o.raw, '$.banner')
               FROM discord_imports i
               JOIN discord_objects o ON o.kind = 'guild' AND o.snowflake = i.guild_id
              WHERE i.origin = 'discord' AND COALESCE(json_extract(i.options, '$.identity'), 1) = 1
                AND (i.phase NOT IN ('agreement', 'structure') OR i.state IN ('running', 'paused'))
              ORDER BY i.created_at, i.id LIMIT 1",
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|(guild, hash)| (Snowflake(guild as u64), hash)))
    }

    pub(crate) async fn discord_banner_mark(&self) -> anyhow::Result<Option<(Snowflake, Mark)>> {
        let row: Option<(i64, String)> =
            sqlx::query_as("SELECT guild_id, raw FROM discord_objects WHERE kind = ? LIMIT 1")
                .bind(MARK)
                .fetch_optional(&self.pool)
                .await?;
        row.map(|(guild, raw)| Ok((Snowflake(guild as u64), serde_json::from_str(&raw)?)))
            .transpose()
    }

    /// Whether a copy of this server is here or on its way.
    pub(crate) async fn is_discord_server_here(&self, guild: Snowflake) -> anyhow::Result<bool> {
        let sql = "SELECT EXISTS (SELECT 1 FROM discord_imports WHERE guild_id = ?)";
        let found = sqlx::query_scalar(sql).bind(to_column(guild));
        Ok(found.fetch_one(&self.pool).await?)
    }

    /// Goes with the server when that is taken out of the Space, and none is written after that.
    pub(crate) async fn set_discord_banner_mark(
        &self,
        guild: Snowflake,
        mark: Mark,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_objects (kind, snowflake, guild_id, raw)
             SELECT ?1, ?2, ?2, ?3 WHERE EXISTS
                (SELECT 1 FROM discord_imports WHERE guild_id = ?2)
             ON CONFLICT DO UPDATE SET raw = excluded.raw",
        )
        .bind(MARK)
        .bind(to_column(guild))
        .bind(serde_json::to_string(&mark)?)
        .execute(&self.writer)
        .await?;
        Ok(())
    }
}
