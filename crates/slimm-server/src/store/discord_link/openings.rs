// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! When a channel begins to send, stops and begins again. What was said while it was closed is
//! never sent, so whatever opens it lets it start at its newest message. One that was closed and
//! opened again before anybody looked is found by the triggers of migration 0523.

use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::channels::{Base, Mode};
use super::jobs::Side;
use crate::ids::ChannelId;
use crate::store::discord_import::to_column;
use crate::store::{Store, now_ms};

const OPEN_TO_HERE: &str = "UPDATE discord_link_channels SET closed_in = NULL, open_since = ?2 WHERE channel_id = ?1 OR parent = ?1";

/// Where a channel that was made here begins.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Start {
    /// Everybody could read it from its first moment.
    First,
    /// It may have been closed for a while.
    Newest,
    /// Not everybody can read it. Nothing of it waits, and once it opens it starts anew.
    Closed,
}

/// What happened in a channel before it had its row, which the triggers did not note: its
/// threads, then what was said, reacted to and pinned in it and in them.
const ALL_SAID_SO_FAR: [&str; 4] = [
    "INSERT INTO discord_link_channels (channel_id, parent, mode, seq_from, read_to)
     SELECT t.id, c.channel_id, c.mode, 0, 0 FROM channels t
       JOIN messages m ON m.id = t.parent_message_id
       JOIN discord_link_channels c ON c.channel_id = m.channel_id AND c.mode IN ('both', 'out')
      WHERE c.channel_id = ?1 AND t.deleted_at IS NULL ON CONFLICT DO NOTHING",
    "INSERT INTO discord_link_outbox (message_id, line, channel_id)
     SELECT m.id, 'words', m.channel_id FROM messages m
       JOIN discord_link_channels c ON c.channel_id = m.channel_id
      WHERE (c.channel_id = ?1 OR c.parent = ?1) AND m.deleted_at IS NULL
      ORDER BY c.parent IS NOT NULL, m.seq ON CONFLICT DO NOTHING",
    "INSERT INTO discord_link_outbox (message_id, line, channel_id)
     SELECT m.id, 'marks', m.channel_id FROM messages m
       JOIN discord_link_channels c ON c.channel_id = m.channel_id
      WHERE (c.channel_id = ?1 OR c.parent = ?1) AND m.deleted_at IS NULL
        AND EXISTS (SELECT 1 FROM reactions r WHERE r.message_id = m.id)
     ON CONFLICT DO NOTHING",
    "INSERT INTO discord_link_outbox (message_id, line, channel_id)
     SELECT m.id, 'pin', m.channel_id FROM messages m
       JOIN discord_link_channels c ON c.channel_id = m.channel_id
      WHERE (c.channel_id = ?1 OR c.parent = ?1) AND m.deleted_at IS NULL
        AND EXISTS (SELECT 1 FROM pinned_messages p WHERE p.message_id = m.id)
     ON CONFLICT DO NOTHING",
];

/// No message has a higher number, so nothing of the channel is noted.
const NOTHING: i64 = i64::MAX;

const OPEN: &str =
    "UPDATE discord_link_channels
        SET closed_out = NULL, is_shut = 0,
            seq_from = COALESCE((SELECT MAX(m.seq) FROM messages m WHERE m.channel_id = discord_link_channels.channel_id), 0)
      WHERE channel_id = ?1 OR parent = ?1";

impl Store {
    /// A channel that was made here and is to be made there: what is said meanwhile waits.
    pub(crate) async fn expect_discord_channel(
        &self,
        id: ChannelId,
        base: &Base,
        start: Start,
    ) -> anyhow::Result<()> {
        let from = match start {
            Start::First => 0,
            Start::Newest | Start::Closed => NOTHING,
        };
        let mut tx = self.begin_write().await?;
        let new = sqlx::query(
            "INSERT INTO discord_link_channels (channel_id, mode, seq_from, read_to, base, is_shut)
             VALUES (?, COALESCE((SELECT mode FROM discord_links WHERE state != 'ended'), 'replies'), ?, 0, ?, ?)
             ON CONFLICT DO NOTHING",
        )
        .bind(id)
        .bind(from)
        .bind(serde_json::to_string(base)?)
        .bind(start == Start::Closed)
        .execute(&mut *tx)
        .await?;
        if new.rows_affected() == 1 {
            let more: &[&str] = match start {
                Start::First => &ALL_SAID_SO_FAR,
                Start::Newest => &[OPEN],
                Start::Closed => &[],
            };
            for sql in more {
                sqlx::query(*sql).bind(id).execute(&mut *tx).await?;
            }
        }
        tx.commit().await?;
        Ok(())
    }

    /// A channel that is still to be made on Discord is not for everybody any more. Said at
    /// once, because it may be open again before anybody looks.
    pub(crate) async fn shut_expected_channel(&self, id: ChannelId) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_channels SET is_shut = 1, seq_from = ?2
              WHERE channel_id = ?1 AND snowflake IS NULL AND parent IS NULL",
        )
        .bind(id)
        .bind(NOTHING)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// A direction an administrator chose. Threads go with their channel. What was said while a
    /// direction was off is not sent later.
    pub(crate) async fn set_discord_link_mode(
        &self,
        id: ChannelId,
        mode: Mode,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let was_off: Option<(bool, bool)> = sqlx::query_as(
            "SELECT mode IN ('in', 'off') AND closed_out IS NULL, mode IN ('out', 'off') AND closed_in IS NULL
               FROM discord_link_channels WHERE channel_id = ?",
        )
        .bind(id)
        .fetch_optional(&mut *tx)
        .await?;
        let (was_out_off, was_in_off) = was_off.unwrap_or_default();
        // One that rights hold closed as well is opened by those.
        if mode.goes_out() && was_out_off {
            sqlx::query(OPEN).bind(id).execute(&mut *tx).await?;
        }
        if mode.comes_in() && was_in_off {
            sqlx::query(OPEN_TO_HERE)
                .bind(id)
                .bind(now_ms())
                .execute(&mut *tx)
                .await?;
        }
        let done = sqlx::query(
            "UPDATE discord_link_channels SET mode = ?2 WHERE channel_id = ?1 OR parent = ?1",
        )
        .bind(id)
        .bind(mode.as_str())
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(done.rows_affected() > 0)
    }

    /// What a channel does that joins from now on.
    pub(crate) async fn set_discord_link_mode_of_all(
        &self,
        link: Uuid,
        mode: Mode,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_links SET mode = ?, updated_at = ? WHERE id = ?")
            .bind(mode.as_str())
            .bind(now_ms())
            .bind(link)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Who may read the channel was compared as it was after so many changes. What was said since
    /// the first of them was said under these rules, unless there was another change by now.
    pub(crate) async fn compared_discord_rules(
        &self,
        id: ChannelId,
        rules: i64,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_channels SET unsure_from = NULL, unsure_at = NULL
              WHERE (channel_id = ?1 OR parent = ?1) AND unsure_from IS NOT NULL
                AND EXISTS (SELECT 1 FROM discord_link_channels h WHERE h.channel_id = ?1 AND h.rules = ?2)",
        )
        .bind(id)
        .bind(rules)
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Why a direction carries nothing, for a channel and its threads. True when that is news.
    pub(crate) async fn close_discord_link_channel(
        &self,
        id: ChannelId,
        from: Side,
        why: &str,
    ) -> anyhow::Result<bool> {
        let sql = match from {
            Side::Discord => {
                "UPDATE discord_link_channels SET closed_in = ?2 WHERE (channel_id = ?1 OR parent = ?1) AND closed_in IS NOT ?2"
            }
            Side::Here => {
                "UPDATE discord_link_channels
                    SET closed_out = ?2, is_shut = 1, seq_from = CASE WHEN snowflake IS NULL AND parent IS NULL THEN ?3 ELSE seq_from END
                  WHERE (channel_id = ?1 OR parent = ?1) AND closed_out IS NOT ?2"
            }
        };
        let query = sqlx::query(sql).bind(id).bind(why);
        let query = match from {
            Side::Discord => query,
            Side::Here => query.bind(NOTHING),
        };
        Ok(query.execute(&self.writer).await?.rows_affected() > 0)
    }

    /// Lets a direction carry again. True when it was closed.
    pub(crate) async fn open_discord_link_channel(
        &self,
        id: ChannelId,
        from: Side,
    ) -> anyhow::Result<bool> {
        let is_closed = match from {
            Side::Discord => {
                "SELECT closed_in IS NOT NULL FROM discord_link_channels WHERE channel_id = ?"
            }
            Side::Here => {
                "SELECT closed_out IS NOT NULL OR is_shut = 1 FROM discord_link_channels WHERE channel_id = ?"
            }
        };
        let mut tx = self.begin_write().await?;
        let was_closed: Option<bool> = sqlx::query_scalar(is_closed)
            .bind(id)
            .fetch_optional(&mut *tx)
            .await?;
        let is_news = was_closed == Some(true);
        if is_news {
            // A thread that was made meanwhile was never closed itself, and starts anew as well.
            match from {
                Side::Discord => sqlx::query(OPEN_TO_HERE).bind(id).bind(now_ms()),
                Side::Here => sqlx::query(OPEN).bind(id),
            }
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(is_news)
    }

    /// A channel of Discord is new to the link and not new there: its past stays where it is.
    pub(crate) async fn begin_discord_channel_now(&self, id: ChannelId) -> anyhow::Result<()> {
        sqlx::query(OPEN_TO_HERE)
            .bind(id)
            .bind(now_ms())
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// More came from Discord than a channel takes at once: up to `to` it is read from there.
    pub(crate) async fn fall_behind_discord(
        &self,
        id: ChannelId,
        to: Snowflake,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "UPDATE discord_link_channels SET behind_to = MAX(COALESCE(behind_to, 0), ?2) WHERE channel_id = ?1",
        )
        .bind(id)
        .bind(to_column(to))
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Everything up to `to` was read, and nothing came meanwhile.
    pub(crate) async fn caught_up_with_discord(
        &self,
        id: ChannelId,
        to: Snowflake,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_link_channels SET behind_to = NULL WHERE channel_id = ?1 AND behind_to <= ?2",
        )
        .bind(id)
        .bind(to_column(to))
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() > 0)
    }
}
