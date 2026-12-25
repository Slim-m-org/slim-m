// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What Discord showed after the walk, kept until the copy has seen that it is here.

use std::collections::HashSet;

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::{QueryBuilder, SqliteConnection};

use super::{from_column, to_column};
use crate::store::Store;

const AT_ONCE: usize = 500;

/// Written with the messages themselves, so that no restart comes between the two.
pub(super) async fn note_caught_up(
    conn: &mut SqliteConnection,
    channel: Snowflake,
    messages: &[Snowflake],
) -> anyhow::Result<()> {
    for some in messages.chunks(AT_ONCE) {
        let mut query = QueryBuilder::new("INSERT INTO discord_caught_up (channel, message) ");
        query.push_values(some, |mut row, message| {
            row.push_bind(to_column(channel))
                .push_bind(to_column(*message));
        });
        query.push(" ON CONFLICT DO NOTHING");
        query.build().execute(&mut *conn).await?;
    }
    Ok(())
}

impl Store {
    pub(crate) async fn discord_channels_caught_up(&self) -> anyhow::Result<HashSet<Snowflake>> {
        let found: Vec<i64> = sqlx::query_scalar("SELECT DISTINCT channel FROM discord_caught_up")
            .fetch_all(&self.pool)
            .await?;
        Ok(found.into_iter().map(from_column).collect())
    }

    /// Which of them are neither here nor known to be left out. One deleted here still is here.
    pub(crate) async fn lost_discord_messages(
        &self,
        key: &[u8; 32],
        channel: Snowflake,
    ) -> anyhow::Result<Vec<Snowflake>> {
        let shown: Vec<i64> = sqlx::query_scalar(
            "SELECT message FROM discord_caught_up c WHERE channel = ?
                AND NOT EXISTS (SELECT 1 FROM discord_count_offsets o
                                 WHERE o.item = c.message AND o.channel = c.channel)",
        )
        .bind(to_column(channel))
        .fetch_all(&self.pool)
        .await?;
        let mut lost = Vec::new();
        for some in shown.chunks(AT_ONCE) {
            let mut query = QueryBuilder::new("SELECT column1 FROM (");
            query.push_values(some, |mut row, message| {
                let id = from_column(*message).imported_uuid(Kind::Message, key);
                row.push_bind(*message).push_bind(id);
            });
            query.push(
                ") WHERE NOT EXISTS (SELECT 1 FROM messages WHERE id = column2 AND channel_id =
                    (SELECT channel_id FROM discord_channels WHERE snowflake = ",
            );
            query.push_bind(to_column(channel)).push("))");
            let found: Vec<i64> = query.build_query_scalar().fetch_all(&self.pool).await?;
            lost.extend(found.into_iter().map(from_column));
        }
        Ok(lost)
    }

    pub(crate) async fn forget_caught_up(&self, channel: Snowflake) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_caught_up WHERE channel = ?")
            .bind(to_column(channel))
            .execute(&self.writer)
            .await?;
        Ok(())
    }
}
