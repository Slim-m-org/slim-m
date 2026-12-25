// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Copied channels that Discord has nothing of any more. Whether their messages go here as well
//! is for an administrator to say, and what they said is kept for the next copy.

use slimm_discord::ids::{Kind, Snowflake};
use sqlx::SqliteConnection;
use uuid::Uuid;

use super::jobs::{Note, write_notes};
use super::{from_column, to_column};
use crate::ids::{ChannelId, MessageId};
use crate::store::{Store, Turn, now_ms};

/// Messages looked at in one step of a deletion.
const AT_ONCE: i64 = 200;
/// Three quarters of a server do not go between two copies.
const NEARLY_ALL: (i64, i64) = (3, 4);
/// The note that such a loss was seen once in this copy, and looked at again.
const NEARLY_ALL_GONE: &str = "nearly_all_gone";

/// A question that waits for an administrator, or is being carried out.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Gone {
    /// The channel or thread here.
    pub channel: ChannelId,
    /// Which question about it this is. An answer to an earlier one does not count.
    pub question: i64,
    pub name: String,
    /// Deleted on Discord, and not only empty.
    pub is_deleted: bool,
    /// How many of its messages were here when it was asked.
    pub messages: i64,
    /// An administrator said yes, and it goes on.
    pub is_going: bool,
}

/// A channel of which Discord shows nothing.
#[derive(Debug, Clone)]
pub(crate) struct Emptied {
    pub channel: Snowflake,
    pub name: String,
    pub messages: i64,
}

/// What becomes of everything that a copy found emptied.
#[derive(Debug)]
pub(crate) enum Settled {
    /// Those marked to be deleted, and those that are a question each.
    Each {
        going: Vec<Emptied>,
        asked: Vec<Emptied>,
    },
    /// So many of all copied messages that Discord is not believed. Their channels are read again.
    TooMuch { lost: i64, all: i64 },
}

/// What an administrator wants deleted.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Going {
    pub channel: Snowflake,
    pub is_deleted: bool,
    /// What was said until then stays.
    pub kept_to: i64,
    pub up_to: i64,
}

impl Store {
    /// Discord shows nothing where so many messages are here. The end of the copy asks about it.
    pub(crate) async fn note_emptied(
        &self,
        guild: i64,
        channel: Snowflake,
        messages: i64,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_gone (channel, guild_id, is_deleted, messages, up_to, is_asked) VALUES (?, ?, 0, ?, ?, 0)
             ON CONFLICT DO UPDATE SET messages = excluded.messages, up_to = excluded.up_to, state = 'open',
                    is_asked = discord_gone.is_asked AND discord_gone.state = 'open',
                    kept_to = CASE discord_gone.state WHEN 'kept' THEN discord_gone.up_to ELSE discord_gone.kept_to END
                    WHERE discord_gone.state != 'deleting'",
        )
        .bind(to_column(channel))
        .bind(guild)
        .bind(messages)
        .bind(now_ms())
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Decides about everything a copy that began at `since` found emptied: up to `few` messages in all are marked to be
    /// deleted, and more is a question about each channel. When it is nearly everything, nothing is decided before a
    /// second look, and after that everything is a question.
    pub(crate) async fn settle_emptied(
        &self,
        import: Uuid,
        (guild, since): (i64, i64),
        few: i64,
    ) -> anyhow::Result<Settled> {
        let mut tx = self.begin_write().await?;
        let (lost, all): (i64, i64) = sqlx::query_as(
            "SELECT COALESCE(SUM(d.copied) FILTER (WHERE g.is_asked = 0), 0), COALESCE(SUM(d.copied), 0)
               FROM discord_channels d
               LEFT JOIN discord_gone g ON g.channel = d.snowflake AND g.state = 'open' AND g.is_deleted = 0
              WHERE d.guild_id = ? AND d.state != 'gone'",
        )
        .bind(guild)
        .fetch_one(&mut *tx)
        .await?;
        let is_nearly_all = lost > 0 && lost * NEARLY_ALL.1 >= all * NEARLY_ALL.0;
        if is_nearly_all && !was_doubted(&mut tx, import).await? {
            look_again(&mut tx, guild).await?;
            let detail = "Discord showed nothing there twice, so each of them is a question";
            let doubt = Note {
                kind: NEARLY_ALL_GONE,
                subject: "nearly everything".to_owned(),
                detail: detail.to_owned(),
                count: 1,
                adds: false,
            };
            write_notes(&mut tx, import, &[doubt]).await?;
            tx.commit().await?;
            return Ok(Settled::TooMuch { lost, all });
        }
        if !is_nearly_all {
            sqlx::query("DELETE FROM discord_import_notes WHERE import_id = ? AND kind = ?")
                .bind(import)
                .bind(NEARLY_ALL_GONE)
                .execute(&mut *tx)
                .await?;
        }
        let rows: Vec<(i64, String, i64, bool)> = sqlx::query_as(
            "SELECT g.channel, d.name, g.messages, g.is_asked != 0
               FROM discord_gone g JOIN discord_channels d ON d.snowflake = g.channel
              WHERE g.guild_id = ? AND g.state = 'open' AND g.is_deleted = 0 AND (g.is_asked = 0 OR g.up_to >= ?) ORDER BY g.channel",
        )
        .bind(guild)
        .bind(since)
        .fetch_all(&mut *tx)
        .await?;
        let is_little = rows.iter().map(|(_, _, messages, _)| messages).sum::<i64>() <= few;
        let (mut going, mut asked) = (Vec::new(), Vec::new());
        for (channel, name, messages, was_asked) in rows {
            let goes = is_little && !is_nearly_all && !was_asked;
            sqlx::query("UPDATE discord_gone SET is_asked = 1, state = ? WHERE channel = ?")
                .bind(if goes { "deleting" } else { "open" })
                .bind(channel)
                .execute(&mut *tx)
                .await?;
            let list = if goes { &mut going } else { &mut asked };
            list.push(Emptied {
                channel: from_column(channel),
                name,
                messages,
            });
        }
        tx.commit().await?;
        Ok(Settled::Each { going, asked })
    }

    /// Asks about every channel that Discord has deleted and that is still here. One that went
    /// with its threads is one question.
    pub(crate) async fn ask_about_deleted(&self, guild: i64) -> anyhow::Result<Vec<String>> {
        let deleted: Vec<(i64, String, i64)> = sqlx::query_as(
            "SELECT d.snowflake, d.name,
                    d.copied + (SELECT COALESCE(SUM(t.copied), 0) FROM discord_channels t
                                 WHERE t.parent = d.snowflake AND t.kind IN (10, 11, 12))
               FROM discord_channels d JOIN channels c ON c.id = d.channel_id
              WHERE d.guild_id = ?1 AND d.state = 'gone' AND d.kind != 4 AND c.deleted_at IS NULL
                AND NOT (d.kind IN (10, 11, 12) AND EXISTS
                    (SELECT 1 FROM discord_channels h WHERE h.snowflake = d.parent AND h.state = 'gone'))",
        )
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let mut asked = Vec::new();
        for (channel, name, messages) in deleted {
            let new = sqlx::query(
                "INSERT INTO discord_gone (channel, guild_id, is_deleted, messages, up_to) VALUES (?, ?, 1, ?, ?)
                 ON CONFLICT DO UPDATE SET is_deleted = 1, messages = excluded.messages,
                        up_to = excluded.up_to, state = 'open', is_asked = 1, kept_to = NULL
                        WHERE discord_gone.is_deleted = 0",
            )
            .bind(channel)
            .bind(guild)
            .bind(messages)
            .bind(now_ms())
            .execute(&self.writer)
            .await?;
            if new.rows_affected() == 1 {
                asked.push(name);
            }
        }
        Ok(asked)
    }

    /// What Discord shows again is no question any more. An answer that was given stays.
    pub(crate) async fn is_not_gone(&self, channel: Snowflake) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for sql in [
            "UPDATE discord_gone SET state = 'kept', up_to = kept_to WHERE channel = ? AND state = 'open' AND kept_to IS NOT NULL",
            "DELETE FROM discord_gone WHERE channel = ? AND state = 'open'",
        ] {
            let done = sqlx::query(sql).bind(to_column(channel));
            done.execute(&mut *tx).await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Up to when an administrator said that a channel's messages stay.
    pub(crate) async fn kept_up_to(&self, channel: Snowflake) -> anyhow::Result<Option<i64>> {
        Ok(sqlx::query_scalar(
            "SELECT CASE state WHEN 'kept' THEN up_to ELSE kept_to END FROM discord_gone WHERE channel = ?",
        )
        .bind(to_column(channel))
        .fetch_optional(&self.pool)
        .await?
        .flatten())
    }

    /// Everything that waits for an answer or is being deleted, the largest first.
    pub(crate) async fn discord_gone(&self) -> anyhow::Result<Vec<Gone>> {
        let rows: Vec<(ChannelId, i64, String, bool, i64, bool)> = sqlx::query_as(
            "SELECT d.channel_id, g.up_to, d.name, g.is_deleted != 0, g.messages, g.state = 'deleting'
               FROM discord_gone g JOIN discord_channels d ON d.snowflake = g.channel
              WHERE g.state IN ('open', 'deleting') AND g.is_asked = 1 AND d.channel_id IS NOT NULL
              ORDER BY g.messages DESC, g.channel",
        )
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows
            .map(
                |(channel, question, name, is_deleted, messages, is_going)| Gone {
                    channel,
                    question,
                    name,
                    is_deleted,
                    messages,
                    is_going,
                },
            )
            .collect())
    }

    /// Writes an administrator's answer down. False when this question is not the open one.
    pub(crate) async fn answer_gone(
        &self,
        Turn { mut tx, .. }: Turn,
        (channel, question): (ChannelId, i64),
        delete: bool,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_gone SET state = ? WHERE state = 'open' AND is_asked = 1 AND up_to = ?
                AND channel = (SELECT snowflake FROM discord_channels WHERE channel_id = ?)",
        )
        .bind(if delete { "deleting" } else { "kept" })
        .bind(question)
        .bind(channel)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(done.rows_affected() == 1)
    }

    pub(crate) async fn next_going(&self) -> anyhow::Result<Option<Going>> {
        let row: Option<(i64, bool, i64, i64)> = sqlx::query_as(
            "SELECT channel, is_deleted != 0, COALESCE(kept_to, -1), up_to FROM discord_gone WHERE state = 'deleting' LIMIT 1",
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|(channel, is_deleted, kept_to, up_to)| Going {
            channel: from_column(channel),
            is_deleted,
            kept_to,
            up_to,
        }))
    }

    pub(crate) async fn end_going(&self, going: &Going) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query(
            "UPDATE discord_channels SET given_up = 1 WHERE snowflake = ?1 OR (?2 AND parent = ?1)",
        )
        .bind(to_column(going.channel))
        .bind(going.is_deleted)
        .execute(&mut *tx)
        .await?;
        sqlx::query(
            "UPDATE discord_gone SET state = IIF(kept_to IS NULL, 'deleted', 'kept') WHERE channel = ? AND state = 'deleting'",
        )
        .bind(to_column(going.channel))
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Discord showed a channel whose messages were given up, and all of it was read: it is like any other again.
    pub(crate) async fn is_shown_again(&self, channel: Snowflake) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for sql in [
            "UPDATE discord_channels SET given_up = 0 WHERE snowflake = ?",
            "DELETE FROM discord_gone WHERE channel = ? AND state = 'deleted'",
        ] {
            let done = sqlx::query(sql).bind(to_column(channel));
            done.execute(&mut *tx).await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// How many messages would go if the channel is given up now.
    pub(crate) async fn count_emptied(
        &self,
        key: &[u8; 32],
        (channel, channel_id): (Snowflake, ChannelId),
    ) -> anyhow::Result<i64> {
        let going = Going {
            channel,
            is_deleted: false,
            kept_to: self.kept_up_to(channel).await?.unwrap_or(-1),
            up_to: now_ms(),
        };
        let (mut after, mut count) = (i64::MIN, 0);
        while let Some((last, found)) = self
            .some_copied_messages(key, (channel_id, &going), after)
            .await?
        {
            after = last;
            count += found.len() as i64;
        }
        Ok(count)
    }

    /// Copied messages of a channel that were said in what `going` is about, after the number `after`, and the last
    /// number looked at; none when that was the end.
    pub(crate) async fn some_copied_messages(
        &self,
        key: &[u8; 32],
        (channel, going): (ChannelId, &Going),
        after: i64,
    ) -> anyhow::Result<Option<(i64, Vec<MessageId>)>> {
        let rows: Vec<(i64, Uuid)> = sqlx::query_as(
            "SELECT seq, id FROM messages WHERE channel_id = ? AND deleted_at IS NULL AND seq > ?
              ORDER BY seq LIMIT ?",
        )
        .bind(channel)
        .bind(after)
        .bind(AT_ONCE)
        .fetch_all(&self.pool)
        .await?;
        let Some((last, _)) = rows.last() else {
            return Ok(None);
        };
        let last = *last;
        let is_meant = |id: &Uuid| {
            Snowflake::from_uuid(*id).is_some_and(|number| {
                let said = number.unix_ms() as i64;
                let is_meant = said > going.kept_to && said <= going.up_to;
                is_meant && number.is_imported(*id, Kind::Message, key)
            })
        };
        let found = rows.into_iter().map(|(_, id)| id).filter(is_meant);
        Ok(Some((last, found.map(MessageId).collect())))
    }
}

async fn was_doubted(conn: &mut SqliteConnection, import: Uuid) -> anyhow::Result<bool> {
    let known =
        "SELECT EXISTS (SELECT 1 FROM discord_import_notes WHERE import_id = ? AND kind = ?)";
    let known = sqlx::query_scalar(known).bind(import).bind(NEARLY_ALL_GONE);
    Ok(known.fetch_one(conn).await?)
}

/// Has the emptied channels read once more, from their newest message.
async fn look_again(conn: &mut SqliteConnection, guild: i64) -> anyhow::Result<()> {
    for sql in [
        "DELETE FROM discord_second_looks
          WHERE channel IN (SELECT channel FROM discord_gone WHERE guild_id = ? AND is_asked = 0)",
        "UPDATE discord_channels SET state = 'checking', reopened = 1, again = 0
          WHERE snowflake IN (SELECT channel FROM discord_gone WHERE guild_id = ? AND is_asked = 0)",
    ] {
        sqlx::query(sql).bind(guild).execute(&mut *conn).await?;
    }
    forget_unasked(conn, guild).await
}

/// What a copy noted and nobody was asked about is worth nothing to the next one, but an earlier
/// answer is.
pub(super) async fn forget_unasked(conn: &mut SqliteConnection, guild: i64) -> anyhow::Result<()> {
    for sql in [
        "UPDATE discord_gone SET state = 'kept', up_to = kept_to, is_asked = 1
          WHERE guild_id = ? AND is_asked = 0 AND kept_to IS NOT NULL",
        "DELETE FROM discord_gone WHERE guild_id = ? AND is_asked = 0",
    ] {
        sqlx::query(sql).bind(guild).execute(&mut *conn).await?;
    }
    Ok(())
}
