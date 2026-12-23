// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What was chosen from a server before, for whoever copies it again.

use std::collections::HashMap;

use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::from_column;
use crate::store::Store;

impl Store {
    /// The channels an earlier copy took and that were still there then.
    pub(crate) async fn discord_channels_chosen_before(
        &self,
        guild: i64,
    ) -> anyhow::Result<Vec<Snowflake>> {
        let channels: Vec<i64> = sqlx::query_scalar(
            "SELECT snowflake FROM discord_channels
              WHERE guild_id = ? AND kind NOT IN (4, 10, 11, 12) AND state NOT IN ('skipped', 'gone')
              ORDER BY snowflake",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        Ok(channels.into_iter().map(from_column).collect())
    }

    /// The options of the last copy of this server before `import`.
    pub(crate) async fn last_discord_options(
        &self,
        guild: i64,
        import: Uuid,
    ) -> anyhow::Result<Option<String>> {
        Ok(sqlx::query_scalar(
            "SELECT options FROM discord_imports WHERE guild_id = ? AND id <> ?
              ORDER BY created_at DESC, id DESC LIMIT 1",
        )
        .bind(guild)
        .bind(import)
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Every channel an earlier copy knew, threads left out, with how many messages it had then.
    pub(crate) async fn discord_channels_known_before(
        &self,
        guild: i64,
    ) -> anyhow::Result<HashMap<Snowflake, i64>> {
        let known: Vec<(i64, i64)> = sqlx::query_as(
            "SELECT snowflake, expected FROM discord_channels
              WHERE guild_id = ? AND kind NOT IN (10, 11, 12)",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        Ok(known
            .into_iter()
            .map(|(id, expected)| (from_column(id), expected))
            .collect())
    }
}
