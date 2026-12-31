// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What was said on Discord and stays there for good. The channels are compared again after every
//! gap, and without a word about it this would look like something that was missed.

use slimm_discord::ids::Snowflake;
use sqlx::SqliteConnection;

use crate::ids::ChannelId;
use crate::store::Store;
use crate::store::discord_import::{from_column, to_column};

/// Writes one stretch down. Stretches of a channel never overlap, so the one a number lies in is
/// the last that begins at it or before it, however many there are.
pub(super) async fn withhold(
    conn: &mut SqliteConnection,
    channel: ChannelId,
    (first, last): (i64, i64),
) -> anyhow::Result<()> {
    let before: Option<(i64, i64)> = sqlx::query_as(
        "SELECT first, last FROM discord_link_withheld WHERE channel_id = ? AND first <= ? ORDER BY first DESC LIMIT 1",
    )
    .bind(channel)
    .bind(first)
    .fetch_optional(&mut *conn)
    .await?;
    let (mut first, mut last) = (first, last);
    if let Some(before) = before.filter(|before| before.1 >= first - 1) {
        if before.1 >= last {
            return Ok(());
        }
        first = before.0;
    }
    let reaches: Option<i64> = sqlx::query_scalar(
        "SELECT MAX(last) FROM discord_link_withheld WHERE channel_id = ? AND first BETWEEN ? AND ?",
    )
    .bind(channel)
    .bind(first)
    .bind(last)
    .fetch_one(&mut *conn)
    .await?;
    last = last.max(reaches.unwrap_or(last));
    sqlx::query("DELETE FROM discord_link_withheld WHERE channel_id = ? AND first BETWEEN ? AND ?")
        .bind(channel)
        .bind(first)
        .bind(last)
        .execute(&mut *conn)
        .await?;
    sqlx::query("INSERT INTO discord_link_withheld (channel_id, first, last) VALUES (?, ?, ?)")
        .bind(channel)
        .bind(first)
        .bind(last)
        .execute(&mut *conn)
        .await?;
    Ok(())
}

impl Store {
    pub(crate) async fn withhold_discord_message(
        &self,
        channel: ChannelId,
        message: Snowflake,
    ) -> anyhow::Result<()> {
        self.withhold_discord_range(channel, (message, message))
            .await
    }

    /// Everything from `first` to `last`, whether or not it is dealt with otherwise.
    pub(crate) async fn withhold_discord_range(
        &self,
        channel: ChannelId,
        (first, last): (Snowflake, Snowflake),
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        withhold(&mut tx, channel, (to_column(first), to_column(last))).await?;
        tx.commit().await?;
        Ok(())
    }

    /// Everything from `first` to `last`, which is dealt with by that. When nothing else was
    /// dealt with since the last time, and nothing in between waits, both are one stretch.
    pub(crate) async fn withhold_discord_stretch(
        &self,
        channel: ChannelId,
        (first, last): (Snowflake, Snowflake),
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        let joined: Option<i64> = sqlx::query_scalar(
            "SELECT w.first FROM discord_link_withheld w JOIN discord_link_channels c ON c.channel_id = w.channel_id
              WHERE w.channel_id = ?1 AND w.last = c.read_to AND w.last < ?2
                AND w.first = (SELECT MAX(first) FROM discord_link_withheld WHERE channel_id = ?1 AND first <= ?2)
                AND NOT EXISTS (SELECT 1 FROM discord_link_notes n
                                 WHERE n.channel = c.snowflake AND n.snowflake BETWEEN w.last AND ?2)",
        )
        .bind(channel)
        .bind(to_column(first))
        .fetch_optional(&mut *tx)
        .await?;
        let from = joined.unwrap_or(to_column(first));
        withhold(&mut tx, channel, (from, to_column(last))).await?;
        sqlx::query(
            "UPDATE discord_link_channels SET read_to = ?2 WHERE channel_id = ?1 AND read_to < ?2",
        )
        .bind(channel)
        .bind(to_column(last))
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Whether one message of a channel there is kept out.
    pub(crate) async fn is_discord_message_withheld(
        &self,
        channel: ChannelId,
        message: Snowflake,
    ) -> anyhow::Result<bool> {
        let at = (message, message);
        Ok(!self
            .withheld_discord_stretches(channel, at)
            .await?
            .is_empty())
    }

    /// The stretches that touch this one, each with its first and last number.
    pub(crate) async fn withheld_discord_stretches(
        &self,
        channel: ChannelId,
        (from, to): (Snowflake, Snowflake),
    ) -> anyhow::Result<Vec<(Snowflake, Snowflake)>> {
        let rows: Vec<(i64, i64)> = sqlx::query_as(
            "SELECT first, last FROM (SELECT first, last FROM discord_link_withheld
                                       WHERE channel_id = ?1 AND first <= ?2 ORDER BY first DESC LIMIT 1)
              WHERE last >= ?2
             UNION ALL
             SELECT first, last FROM discord_link_withheld WHERE channel_id = ?1 AND first > ?2 AND first <= ?3",
        )
        .bind(channel)
        .bind(to_column(from))
        .bind(to_column(to))
        .fetch_all(&self.pool)
        .await?;
        let read = |(first, last)| (from_column(first), from_column(last));
        Ok(rows.into_iter().map(read).collect())
    }

    /// `edited_at` is Discord's time of the edit. A later one can cross again.
    pub(crate) async fn withhold_discord_edit(
        &self,
        message: Snowflake,
        edited_at: i64,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_withheld_edits (snowflake, edited_at) VALUES (?, ?)
             ON CONFLICT DO UPDATE SET edited_at = MAX(edited_at, excluded.edited_at)",
        )
        .bind(to_column(message))
        .bind(edited_at)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    pub(crate) async fn is_discord_edit_withheld(
        &self,
        message: Snowflake,
        edited_at: i64,
    ) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_link_withheld_edits WHERE snowflake = ? AND edited_at >= ?)",
        )
        .bind(to_column(message))
        .bind(edited_at)
        .fetch_one(&self.pool)
        .await?)
    }
}

#[cfg(test)]
mod tests {
    use sqlx::Connection;
    use uuid::Uuid;

    use super::*;

    /// Whatever order they come in, what is kept is every number once.
    #[tokio::test]
    async fn stretches_that_overlap_become_one() {
        let mut conn = SqliteConnection::connect("sqlite::memory:").await.unwrap();
        sqlx::query("CREATE TABLE discord_link_withheld (channel_id BLOB, first INTEGER, last INTEGER, PRIMARY KEY (channel_id, first)) STRICT, WITHOUT ROWID")
            .execute(&mut conn)
            .await
            .unwrap();
        type Stretches = &'static [(i64, i64)];
        let cases: [(Stretches, Stretches); 8] = [
            (&[(10, 20), (30, 40)], &[(10, 20), (30, 40)]),
            (&[(10, 20), (15, 30)], &[(10, 30)]),
            (&[(15, 30), (10, 20)], &[(10, 30)]),
            (&[(10, 40), (20, 30)], &[(10, 40)]),
            (&[(20, 30), (10, 40)], &[(10, 40)]),
            (&[(10, 20), (21, 30)], &[(10, 30)]),
            (&[(10, 12), (20, 22), (30, 45), (11, 40)], &[(10, 45)]),
            (&[(10, 20), (10, 15), (10, 25)], &[(10, 25)]),
        ];
        for (added, wanted) in cases {
            let channel = ChannelId(Uuid::now_v7());
            for one in added {
                withhold(&mut conn, channel, *one).await.unwrap();
            }
            let sql =
                "SELECT first, last FROM discord_link_withheld WHERE channel_id = ? ORDER BY first";
            let kept: Vec<(i64, i64)> = sqlx::query_as(sql)
                .bind(channel)
                .fetch_all(&mut conn)
                .await
                .unwrap();
            assert_eq!(kept, wanted, "{added:?}");
        }
    }
}
