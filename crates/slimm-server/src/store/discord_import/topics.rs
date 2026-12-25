// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The topics Discord had, to be written again once the people in them have names.

use std::collections::HashMap;

use slimm_discord::ids::Snowflake;

use super::from_column;
use crate::ids::ChannelId;
use crate::store::Store;

impl Store {
    /// Every channel and thread of a server by its name there.
    pub(crate) async fn discord_channel_names(
        &self,
        guild: i64,
    ) -> anyhow::Result<HashMap<Snowflake, String>> {
        let names: Vec<(i64, String)> =
            sqlx::query_as("SELECT snowflake, name FROM discord_channels WHERE guild_id = ?")
                .bind(guild)
                .fetch_all(&self.pool)
                .await?;
        Ok(names
            .into_iter()
            .map(|(id, name)| (from_column(id), name))
            .collect())
    }

    pub(crate) async fn discord_topics_with_people(
        &self,
        guild: i64,
    ) -> anyhow::Result<Vec<(ChannelId, String)>> {
        Ok(sqlx::query_as(
            "SELECT channel_id, raw ->> 'topic' FROM discord_channels
              WHERE guild_id = ? AND channel_id IS NOT NULL AND instr(raw ->> 'topic', '<@') > 0",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?)
    }

    pub(crate) async fn replace_channel_topic(
        &self,
        channel: ChannelId,
        old: &str,
        new: &str,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query("UPDATE channels SET topic = ? WHERE id = ? AND topic = ?")
            .bind(new)
            .bind(channel)
            .bind(old)
            .execute(&self.writer)
            .await?;
        Ok(done.rows_affected() == 1)
    }
}
