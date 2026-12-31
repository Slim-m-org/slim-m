// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What was said on Discord, as live messages here: unlike a copied history they are news.

use std::collections::{HashMap, HashSet};

use slimm_discord::ids::Snowflake;
use sqlx::{QueryBuilder, SqliteConnection};
use uuid::Uuid;

use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::discord_import::{
    PersonRow, PlacedMessage, Target, blocked_among, from_column, insert_messages, save_person,
    to_column,
};
use crate::store::{MessageDeletion, Store, now_ms};

#[derive(Debug, Default)]
pub(crate) struct Arrived {
    /// What was not here before with its number here, oldest first.
    pub messages: Vec<(MessageId, i64)>,
    pub people: Vec<(Snowflake, UserId)>,
}

/// A message of Discord that has to be looked at once more.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct Noted {
    pub channel: Snowflake,
    pub message: Snowflake,
    pub is_gone: bool,
    /// An administrator let this delete go.
    pub is_free: bool,
    pub version: i64,
}

impl Store {
    /// Appends messages of one channel, oldest first. What is here, or was and is deleted, is
    /// left alone, so the same page can come twice.
    pub(crate) async fn append_from_discord(
        &self,
        (guild, key): (Snowflake, &[u8; 32]),
        (channel, channel_id): (Snowflake, ChannelId),
        (messages, people): (&[PlacedMessage], &[PersonRow]),
        authors: &HashMap<Snowflake, UserId>,
    ) -> anyhow::Result<Arrived> {
        let names_shown = self.imported_names_shown().await?;
        let mut tx = self.begin_write().await?;
        let everybody = people.iter().map(|person| Snowflake(person.snowflake));
        let everybody = everybody.chain(messages.iter().filter_map(|m| m.author));
        let blocked = blocked_among(&mut tx, key, everybody).await?;
        let mut arrived = Arrived::default();
        for person in people {
            let id = Snowflake(person.snowflake);
            if !blocked.contains(&id) {
                let user = save_person(&mut tx, (guild, key), person, names_shown).await?;
                arrived.people.push((id, user));
            }
        }
        let fresh: HashMap<_, _> = arrived.people.iter().copied().collect();
        let mut new = Vec::with_capacity(messages.len());
        for message in messages {
            let is_out = message
                .author
                .is_some_and(|author| blocked.contains(&author));
            if !is_out && !is_here(&mut tx, message.id).await? {
                new.push(message);
            }
        }
        let Some(newest) = new.last().map(|message| message.snowflake) else {
            tx.commit().await?;
            return Ok(arrived);
        };
        let count = new.len() as i64;
        let next: i64 = sqlx::query_scalar(
            "UPDATE channel_seq_counters SET next_seq = next_seq + ? WHERE channel_id = ? AND stream = 'message'
             RETURNING next_seq",
        )
        .bind(count)
        .bind(channel_id)
        .fetch_one(&mut *tx)
        .await?;
        let author = |id: &Snowflake| fresh.get(id).or_else(|| authors.get(id)).copied();
        let placed: Vec<_> = new
            .iter()
            .enumerate()
            .map(|(n, message)| {
                let author = message.author.as_ref().and_then(author);
                (next - count + n as i64, *message, author)
            })
            .collect();
        let target = Target {
            key,
            channel,
            channel_id,
        };
        let added = insert_messages(&mut tx, &target, &placed).await?;
        sqlx::query(
            "UPDATE discord_channels SET copied = copied + ?1, top = MAX(COALESCE(top, 0), ?2) WHERE snowflake = ?3",
        )
        .bind(added as i64)
        .bind(to_column(newest))
        .bind(to_column(channel))
        .execute(&mut *tx)
        .await?;
        let newest_at = new.iter().map(|message| message.created_at).max();
        sqlx::query(
            "UPDATE discord_links SET last_message_at = MAX(COALESCE(last_message_at, 0), ?) WHERE state != 'ended'",
        )
        .bind(newest_at)
        .execute(&mut *tx)
        .await?;
        for (seq, message, _) in &placed {
            if let Some(there) = message.reply_to {
                answer_ours(&mut tx, message.id, there).await?;
            }
            // They came from there, so there is nothing to tell.
            sqlx::query("DELETE FROM discord_link_outbox WHERE message_id = ?")
                .bind(message.id)
                .execute(&mut *tx)
                .await?;
            arrived.messages.push((MessageId(message.id), *seq));
        }
        tx.commit().await?;
        Ok(arrived)
    }

    /// What was said before the sync began is no news: whoever had read a channel up to `from`
    /// has read it up to `to`. Whoever is named in it finds the channel unread from there.
    pub(crate) async fn is_history_from_discord(
        &self,
        channel: ChannelId,
        (from, to): (i64, i64),
        named: &[(UserId, i64)],
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        let now = now_ms();
        for (user, seq) in named {
            sqlx::query(
                "INSERT INTO read_states (user_id, channel_id, last_read_seq, updated_at)
                 SELECT ?1, channel_id, ?3 - 1, ?4 FROM copied_history WHERE channel_id = ?2 AND read_to >= ?5
                 ON CONFLICT (user_id, channel_id) DO UPDATE SET last_read_seq = ?3 - 1, updated_at = ?4
                  WHERE last_read_seq BETWEEN ?5 AND ?3 - 2",
            )
            .bind(user)
            .bind(channel)
            .bind(seq)
            .bind(now)
            .bind(from)
            .execute(&mut *tx)
            .await?;
        }
        let mut read = QueryBuilder::new("UPDATE read_states SET last_read_seq = ");
        read.push_bind(to).push(", updated_at = ").push_bind(now);
        read.push(" WHERE channel_id = ").push_bind(channel);
        read.push(" AND last_read_seq >= ").push_bind(from);
        read.push(" AND last_read_seq < ").push_bind(to);
        read.push(" AND user_id NOT IN (");
        let mut users = read.separated(", ");
        for (user, _) in named {
            users.push_bind(*user);
        }
        read.push(")").build().execute(&mut *tx).await?;
        sqlx::query("UPDATE copied_history SET read_to = ?1 WHERE channel_id = ?2 AND read_to BETWEEN ?3 AND ?1")
            .bind(to)
            .bind(channel)
            .bind(from)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Which of these are here, deleted ones too.
    pub(crate) async fn known_messages(&self, ids: &[Uuid]) -> anyhow::Result<HashSet<Uuid>> {
        let mut conn = self.pool.acquire().await?;
        let mut known = HashSet::new();
        for id in ids {
            if is_here(&mut conn, *id).await? {
                known.insert(*id);
            }
        }
        Ok(known)
    }

    /// Pins a message, or takes it down, because Discord did. While a change made here is on its
    /// way there, that one holds, and so does a pin of a member where pins do not go there. True
    /// when it changed something.
    pub(crate) async fn pin_from_discord(
        &self,
        (channel, message): (ChannelId, MessageId),
        is_pinned: bool,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let is_waiting: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_link_outbox WHERE message_id = ? AND line = 'pin')",
        )
        .bind(message)
        .fetch_one(&mut *tx)
        .await?;
        if is_waiting {
            return Ok(false);
        }
        let done = match is_pinned {
            true => {
                sqlx::query(
                    "INSERT INTO pinned_messages (channel_id, message_id, pinned_at)
                     SELECT channel_id, id, ?3 FROM messages WHERE id = ?2 AND channel_id = ?1 AND deleted_at IS NULL
                     ON CONFLICT DO NOTHING",
                )
                .bind(channel)
                .bind(message)
                .bind(now_ms())
                .execute(&mut *tx)
                .await?
            }
            false => {
                sqlx::query(
                    "DELETE FROM pinned_messages WHERE channel_id = ?1 AND message_id = ?2
                        AND (pinned_by IS NULL OR EXISTS (SELECT 1 FROM discord_link_channels
                                                           WHERE channel_id = ?1 AND mode IN ('both', 'out')))",
                )
                    .bind(channel)
                    .bind(message)
                    .execute(&mut *tx)
                    .await?
            }
        };
        sqlx::query("DELETE FROM discord_link_outbox WHERE message_id = ? AND line = 'pin'")
            .bind(message)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(done.rows_affected() > 0)
    }

    /// Deletes a message because it is gone on Discord, as nobody's doing. With a `key` it was
    /// copied from there, and forwards of it live on; without one it was sent there by the link.
    pub(crate) async fn delete_from_discord(
        &self,
        key: Option<&[u8; 32]>,
        (channel, message): (ChannelId, MessageId),
    ) -> anyhow::Result<MessageDeletion> {
        match key {
            Some(key) => self.delete_discord_message(key, channel, message).await,
            None => self.delete_message_as(message, None).await,
        }
    }

    /// A message of Discord that has to be looked at once more. Deleted wins.
    pub(crate) async fn note_from_discord(
        &self,
        channel: Snowflake,
        message: Snowflake,
        is_gone: bool,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_link_notes (snowflake, channel, is_gone, created_at) VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT DO UPDATE SET is_gone = MAX(is_gone, excluded.is_gone), version = version + 1",
        )
        .bind(to_column(message))
        .bind(to_column(channel))
        .bind(is_gone)
        .bind(now_ms())
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    pub(crate) async fn is_noted_from_discord(&self, message: Snowflake) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_link_notes WHERE snowflake = ?)",
        )
        .bind(to_column(message))
        .fetch_one(&self.pool)
        .await?)
    }

    /// The oldest notes after a number, in the order of the messages.
    pub(crate) async fn notes_from_discord(&self, after: Snowflake) -> anyhow::Result<Vec<Noted>> {
        let rows: Vec<(i64, i64, bool, bool, i64)> = sqlx::query_as(
            "SELECT snowflake, channel, is_gone, is_free, version FROM discord_link_notes
              WHERE snowflake > ? ORDER BY snowflake LIMIT 200",
        )
        .bind(to_column(after))
        .fetch_all(&self.pool)
        .await?;
        let noted = |(message, channel, is_gone, is_free, version)| Noted {
            channel: from_column(channel),
            message: from_column(message),
            is_gone,
            is_free,
            version,
        };
        Ok(rows.into_iter().map(noted).collect())
    }

    /// Dealt with, unless it was noted again meanwhile.
    pub(crate) async fn settle_from_discord(&self, noted: &Noted) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_link_notes WHERE snowflake = ? AND version = ?")
            .bind(to_column(noted.message))
            .bind(noted.version)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Whether the walk through a channel's history has come to its end.
    pub(crate) async fn is_discord_channel_walked(
        &self,
        channel: Snowflake,
    ) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar(
            "SELECT NOT EXISTS (SELECT 1 FROM discord_channels WHERE snowflake = ? AND state IN ('waiting', 'reading'))",
        )
        .bind(to_column(channel))
        .fetch_one(&self.pool)
        .await?)
    }
}

/// A reply to something that was said here and only carried there finds the original.
async fn answer_ours(
    conn: &mut SqliteConnection,
    reply: Uuid,
    there: Snowflake,
) -> anyhow::Result<()> {
    let ours: Option<Uuid> =
        sqlx::query_scalar("SELECT message_id FROM discord_link_messages WHERE snowflake = ?")
            .bind(to_column(there))
            .fetch_optional(&mut *conn)
            .await?;
    let Some(ours) = ours else {
        return Ok(());
    };
    sqlx::query("DELETE FROM discord_import_replies WHERE child = ?")
        .bind(reply)
        .execute(&mut *conn)
        .await?;
    sqlx::query("UPDATE messages SET reply_to_id = ? WHERE id = ?")
        .bind(ours)
        .bind(reply)
        .execute(&mut *conn)
        .await?;
    Ok(())
}

async fn is_here(conn: &mut SqliteConnection, id: Uuid) -> anyhow::Result<bool> {
    Ok(
        sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM messages WHERE id = ?)")
            .bind(id)
            .fetch_one(conn)
            .await?,
    )
}
