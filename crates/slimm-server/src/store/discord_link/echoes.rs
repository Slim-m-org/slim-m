// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What was carried lately, as hashes, so that another bridge is noticed after a restart too.

use uuid::Uuid;

use crate::ids::ChannelId;
use crate::store::Store;

/// Something that was carried: where, its hash, whose it is on their own side, and when.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Carried {
    pub channel: ChannelId,
    pub mark: Vec<u8>,
    pub author: Uuid,
    pub at: i64,
}

impl Store {
    /// Writes these down, and forgets what is older than `since`.
    pub(crate) async fn carried_with_discord(
        &self,
        all: &[Carried],
        since: i64,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query("DELETE FROM discord_link_echoes WHERE at < ?")
            .bind(since)
            .execute(&mut *tx)
            .await?;
        for one in all {
            sqlx::query(
                "INSERT INTO discord_link_echoes (channel_id, mark, author, at)
                 SELECT ?1, ?2, ?3, ?4 WHERE EXISTS (SELECT 1 FROM channels WHERE id = ?1)
                 ON CONFLICT DO UPDATE SET author = excluded.author, at = excluded.at",
            )
            .bind(one.channel)
            .bind(&one.mark)
            .bind(one.author)
            .bind(one.at)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Everything since `since`; what is older goes.
    pub(crate) async fn carried_lately(&self, since: i64) -> anyhow::Result<Vec<Carried>> {
        sqlx::query("DELETE FROM discord_link_echoes WHERE at < ?")
            .bind(since)
            .execute(&self.writer)
            .await?;
        let rows: Vec<(ChannelId, Vec<u8>, Uuid, i64)> =
            sqlx::query_as("SELECT channel_id, mark, author, at FROM discord_link_echoes")
                .fetch_all(&self.pool)
                .await?;
        let carried = |(channel, mark, author, at)| Carried {
            channel,
            mark,
            author,
            at,
        };
        Ok(rows.into_iter().map(carried).collect())
    }
}
