// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which message here is which message there, and the webhooks they went through.

use slimm_discord::ids::Snowflake;
use sqlx::Row;
use uuid::Uuid;

use super::withheld::withhold;
use crate::ids::{ChannelId, MessageId};
use crate::store::discord_import::{from_column, to_column, words};
use crate::store::{Store, now_ms};

const TOKEN: &str = "discord-link-webhook";

words!(PairState {
    Sending = "sending",
    Sent = "sent",
    Skipped = "skipped"
});

/// One part of a message here, on Discord. A long text is several of them.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Pair {
    pub message: MessageId,
    pub part: i64,
    pub snowflake: Option<Snowflake>,
    /// The channel or thread it is in there.
    pub place: Snowflake,
    pub webhook: Snowflake,
    pub state: PairState,
    pub at: i64,
    /// A hash of what Discord was last sent.
    pub sent: Option<Vec<u8>>,
    /// A hash of the name and words, by which it is found there when no answer came.
    pub mark: Option<Vec<u8>>,
    /// The link is taking it back itself, so its end on Discord means nothing here.
    pub is_leaving: bool,
}

impl Pair {
    /// Whether people on Discord can see it.
    pub fn is_there(&self) -> bool {
        self.state == PairState::Sent && !self.is_leaving && self.snowflake.is_some()
    }
}

#[derive(Clone)]
pub(crate) struct Hook {
    pub id: Snowflake,
    pub channel: Snowflake,
    pub token: String,
}

const COLUMNS: &str =
    "message_id, part, snowflake, place, webhook, state, at, sent, mark, is_leaving";

fn pair_of(row: &sqlx::sqlite::SqliteRow) -> anyhow::Result<Pair> {
    Ok(Pair {
        message: row.try_get("message_id")?,
        part: row.try_get("part")?,
        snowflake: row.try_get::<Option<i64>, _>("snowflake")?.map(from_column),
        place: from_column(row.try_get("place")?),
        webhook: from_column(row.try_get("webhook")?),
        state: PairState::parse(row.try_get("state")?)?,
        at: row.try_get("at")?,
        sent: row.try_get("sent")?,
        mark: row.try_get("mark")?,
        is_leaving: row.try_get("is_leaving")?,
    })
}

impl Store {
    pub(crate) async fn discord_pairs(&self, message: MessageId) -> anyhow::Result<Vec<Pair>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_link_messages WHERE message_id = ? ORDER BY part"
        );
        let rows = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(message)
            .fetch_all(&self.pool)
            .await?;
        rows.iter().map(pair_of).collect()
    }

    /// The message here that a number there stands for, when the link sent it.
    pub(crate) async fn discord_pair_of(&self, there: Snowflake) -> anyhow::Result<Option<Pair>> {
        let sql = format!("SELECT {COLUMNS} FROM discord_link_messages WHERE snowflake = ?");
        let row = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(to_column(there))
            .fetch_optional(&self.pool)
            .await?;
        row.as_ref().map(pair_of).transpose()
    }

    /// What is on its way into a channel or thread there. At most one is.
    pub(crate) async fn discord_pair_on_its_way(
        &self,
        place: Snowflake,
    ) -> anyhow::Result<Option<Pair>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_link_messages WHERE place = ? AND state = 'sending' LIMIT 1"
        );
        let row = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(to_column(place))
            .fetch_optional(&self.pool)
            .await?;
        row.as_ref().map(pair_of).transpose()
    }

    /// What is on its way through a webhook, wherever that writes to by now.
    pub(crate) async fn discord_pair_through(
        &self,
        webhook: Snowflake,
    ) -> anyhow::Result<Vec<Pair>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_link_messages WHERE webhook = ? AND state = 'sending'"
        );
        let rows = sqlx::query(sqlx::AssertSqlSafe(sql))
            .bind(to_column(webhook))
            .fetch_all(&self.pool)
            .await?;
        rows.iter().map(pair_of).collect()
    }

    /// Written down before the request leaves, so that a crash cannot make two of it.
    pub(crate) async fn sending_to_discord(&self, pair: &Pair) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_messages (message_id, part, place, webhook, state, at, sent, mark)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
             ON CONFLICT DO UPDATE SET place = excluded.place, webhook = excluded.webhook, state = excluded.state,
                 at = excluded.at, sent = excluded.sent, mark = excluded.mark, snowflake = NULL, is_leaving = 0",
        )
        .bind(pair.message)
        .bind(pair.part)
        .bind(to_column(pair.place))
        .bind(to_column(pair.webhook))
        .bind(pair.state.as_str())
        .bind(now_ms())
        .bind(&pair.sent)
        .bind(&pair.mark)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// It arrived in this channel or thread under this number; false when something else has the number already.
    pub(crate) async fn sent_to_discord(
        &self,
        (message, part): (MessageId, i64),
        (place, there): (Snowflake, Snowflake),
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE OR IGNORE discord_link_messages SET snowflake = ?1, place = ?4, state = 'sent', mark = NULL
              WHERE message_id = ?2 AND part = ?3",
        )
        .bind(to_column(there))
        .bind(message)
        .bind(part)
        .bind(to_column(place))
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    /// It arrived in a channel it was not meant for, so it has to leave again.
    pub(crate) async fn strayed_on_discord(
        &self,
        (message, part): (MessageId, i64),
        (place, there): (Snowflake, Snowflake),
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE OR IGNORE discord_link_messages
                SET snowflake = ?1, place = ?2, state = 'sent', mark = NULL, is_leaving = 1
              WHERE message_id = ?3 AND part = ?4",
        )
        .bind(to_column(there))
        .bind(to_column(place))
        .bind(message)
        .bind(part)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Said before the request that takes it back, so that its answer is not needed.
    pub(crate) async fn leaves_discord(
        &self,
        (message, part): (MessageId, i64),
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_messages SET is_leaving = 1 WHERE message_id = ? AND part = ?",
        )
        .bind(message)
        .bind(part)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Discord has older words than this server, and keeps them until the next change.
    pub(crate) async fn is_old_on_discord(&self, message: MessageId) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_link_messages SET sent = NULL WHERE message_id = ?")
            .bind(message)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Discord has other words of it now.
    pub(crate) async fn edited_on_discord(
        &self,
        (message, part): (MessageId, i64),
        sent: &[u8],
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_link_messages SET sent = ? WHERE message_id = ? AND part = ?")
            .bind(sent)
            .bind(message)
            .bind(part)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// A part that was there and is not any more. Its number stays as one that never comes here:
    /// Discord may tell of its beginning once more, and nobody would know it as ours.
    pub(crate) async fn is_gone_from_discord(&self, pair: &Pair) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        if let Some(there) = pair.snowflake {
            let channel: Option<ChannelId> = sqlx::query_scalar(
                "SELECT channel_id FROM discord_link_channels WHERE snowflake = ?",
            )
            .bind(to_column(pair.place))
            .fetch_optional(&mut *tx)
            .await?;
            if let Some(channel) = channel {
                let there = to_column(there);
                withhold(&mut tx, channel, (there, there)).await?;
            }
        }
        sqlx::query(
            "DELETE FROM discord_link_messages WHERE message_id = ? AND part = ? AND snowflake IS ?",
        )
        .bind(pair.message)
        .bind(pair.part)
        .bind(pair.snowflake.map(to_column))
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// A part that never got there.
    pub(crate) async fn forget_discord_pair(
        &self,
        (message, part): (MessageId, i64),
    ) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_link_messages WHERE message_id = ? AND part = ?")
            .bind(message)
            .bind(part)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Every number our messages have in a stretch of a channel there.
    pub(crate) async fn discord_pairs_between(
        &self,
        place: Snowflake,
        (from, to): (Snowflake, Snowflake),
    ) -> anyhow::Result<Vec<(Snowflake, MessageId)>> {
        let rows: Vec<(i64, MessageId)> = sqlx::query_as(
            "SELECT p.snowflake, p.message_id FROM discord_link_messages p JOIN messages m ON m.id = p.message_id
              WHERE p.snowflake BETWEEN ? AND ? AND p.place = ? AND m.deleted_at IS NULL",
        )
        .bind(to_column(from))
        .bind(to_column(to))
        .bind(to_column(place))
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|(there, here)| (from_column(there), here))
            .collect())
    }

    /// Live messages here that were copied from a stretch of a channel there, by their number.
    pub(crate) async fn copied_between(
        &self,
        channel: ChannelId,
        (from, to): (i64, i64),
    ) -> anyhow::Result<Vec<(MessageId, Option<i64>)>> {
        // Sent and shown times differ for a few, so the caller compares the numbers themselves.
        Ok(sqlx::query_as(
            "SELECT id, edited_at FROM messages
              WHERE channel_id = ? AND deleted_at IS NULL AND created_at BETWEEN ? AND ?",
        )
        .bind(channel)
        .bind(from)
        .bind(to)
        .fetch_all(&self.pool)
        .await?)
    }

    pub(crate) async fn keep_discord_webhook(&self, link: Uuid, hook: &Hook) -> anyhow::Result<()> {
        let sealed = self.data_key.seal(TOKEN, &hook.token)?;
        sqlx::query(
            "INSERT INTO discord_link_webhooks (id, link_id, snowflake, token) VALUES (?, ?, ?, ?)
             ON CONFLICT DO UPDATE SET token = excluded.token, link_id = excluded.link_id",
        )
        .bind(to_column(hook.id))
        .bind(link)
        .bind(to_column(hook.channel))
        .bind(sealed)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// The webhooks that can still be used, and whether each was made through the gate of the host.
    pub(crate) async fn discord_webhooks(&self) -> anyhow::Result<Vec<(Hook, bool)>> {
        let rows: Vec<(i64, i64, String, bool)> = sqlx::query_as(
            "SELECT w.id, w.snowflake, w.token, l.is_hosted FROM discord_link_webhooks w
               JOIN discord_links l ON l.id = w.link_id WHERE w.token IS NOT NULL ORDER BY w.id",
        )
        .fetch_all(&self.pool)
        .await?;
        rows.into_iter()
            .map(|(id, channel, sealed, is_hosted)| {
                let hook = Hook {
                    id: from_column(id),
                    channel: from_column(channel),
                    token: self.data_key.open(TOKEN, &sealed)?,
                };
                Ok((hook, is_hosted))
            })
            .collect()
    }

    /// The numbers of every webhook that was ever ours.
    pub(crate) async fn discord_webhook_ids(&self) -> anyhow::Result<Vec<Snowflake>> {
        let ids: Vec<i64> = sqlx::query_scalar("SELECT id FROM discord_link_webhooks")
            .fetch_all(&self.pool)
            .await?;
        Ok(ids.into_iter().map(from_column).collect())
    }

    /// It is deleted on Discord. Its number stays: what it posted is still ours.
    pub(crate) async fn drop_discord_webhook(&self, id: Snowflake) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_link_webhooks SET token = NULL WHERE id = ?")
            .bind(to_column(id))
            .execute(&self.writer)
            .await?;
        Ok(())
    }
}
