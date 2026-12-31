// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Channels of Discord that wait until the link has made one of its own there.

use slimm_discord::ids::Snowflake;

use crate::ids::ChannelId;
use crate::store::Store;
use crate::store::discord_import::{from_column, to_column};

/// One of them. The last message heard in it is still to be read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Unsettled {
    pub there: Snowflake,
    pub new_since: i64,
    pub last: Option<Snowflake>,
}

impl Store {
    pub(crate) async fn leave_unsettled(
        &self,
        there: Snowflake,
        new_since: i64,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_unsettled (snowflake, new_since) VALUES (?, ?) ON CONFLICT DO NOTHING",
        )
        .bind(to_column(there))
        .bind(new_since)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    pub(crate) async fn is_unsettled(&self, there: Snowflake) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_link_unsettled WHERE snowflake = ?)",
        )
        .bind(to_column(there))
        .fetch_one(&self.pool)
        .await?)
    }

    /// A message was said in one of them, or in a thread of one, which waits like its channel
    /// from then on. False when `head` is none.
    pub(crate) async fn heard_unsettled(
        &self,
        (place, head): (Snowflake, Snowflake),
        message: Snowflake,
    ) -> anyhow::Result<bool> {
        if !self.is_unsettled(head).await? {
            return Ok(false);
        }
        let done = sqlx::query(
            "INSERT INTO discord_link_unsettled (snowflake, new_since, last)
             SELECT ?1, new_since, ?3 FROM discord_link_unsettled WHERE snowflake = ?2
             ON CONFLICT DO UPDATE SET last = MAX(COALESCE(last, 0), excluded.last)",
        )
        .bind(to_column(place))
        .bind(to_column(head))
        .bind(to_column(message))
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// A thread is always younger than its channel, so it comes after it.
    pub(crate) async fn first_unsettled(&self) -> anyhow::Result<Option<Unsettled>> {
        let row: Option<(i64, i64, Option<i64>)> = sqlx::query_as(
            "SELECT snowflake, new_since, last FROM discord_link_unsettled ORDER BY snowflake LIMIT 1",
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|(there, new_since, last)| Unsettled {
            there: from_column(there),
            new_since,
            last: last.map(from_column),
        }))
    }

    pub(crate) async fn has_settled(&self, there: Snowflake) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_link_unsettled WHERE snowflake = ?")
            .bind(to_column(there))
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Every channel is about to be looked at.
    pub(crate) async fn forget_unsettled(&self) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_link_unsettled")
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Reads a channel from its first message on. It is linked since a moment ago, and what was
    /// said in it before counts as well.
    pub(crate) async fn read_discord_channel_from_its_first(
        &self,
        id: ChannelId,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_channels SET read_to = MIN(read_to, snowflake) WHERE channel_id = ?",
        )
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(())
    }
}
