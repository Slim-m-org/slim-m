// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reactions and votes from Discord: counted, and by name for people who are here as well.

use sqlx::SqliteConnection;
use uuid::Uuid;

use super::jobs::Cursor;
use crate::ids::{MessageId, UserId};
use crate::store::{Store, now_ms};

/// Somebody put a reaction on a message there, or took it back.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Reacted<'a> {
    pub message: MessageId,
    pub emoji: &'a str,
    /// The member here who it was, if they linked their account.
    pub by: Option<UserId>,
    pub is_on: bool,
    /// They may not react here. Theirs is written down and not shown, so that it is known whose
    /// it is when Discord is asked for its counts.
    pub is_barred: bool,
    /// Discord's counts are asked for after this, and may have it already.
    pub is_counted: bool,
}

impl Store {
    /// One reaction, together with the event that told of it: it counts exactly once.
    /// False when the event was dealt with before or changed nothing.
    pub(crate) async fn react_from_discord(
        &self,
        link: Uuid,
        cursor: &Cursor,
        reacted: &Reacted<'_>,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let is_new = sqlx::query(
            "UPDATE discord_links SET session = ?1, session_url = ?2, session_seq = ?3
              WHERE id = ?4 AND (session IS NOT ?1 OR session_seq < ?3)",
        )
        .bind(&cursor.session)
        .bind(&cursor.url)
        .bind(cursor.seq)
        .bind(link)
        .execute(&mut *tx)
        .await?;
        if is_new.rows_affected() == 0 {
            return Ok(false);
        }
        let is_live: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM messages WHERE id = ? AND deleted_at IS NULL)",
        )
        .bind(reacted.message)
        .fetch_one(&mut *tx)
        .await?;
        let is_changed = match (is_live, reacted.by) {
            (false, _) => false,
            (true, Some(member)) => react_as(&mut tx, reacted, member).await?,
            (true, None) => count_one(&mut tx, reacted).await?,
        };
        tx.commit().await?;
        Ok(is_changed)
    }

    /// The counts Discord has of people who are not here. True when they were different.
    pub(crate) async fn set_discord_counts(
        &self,
        message: MessageId,
        counts: &[(String, i64)],
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let before: Vec<(String, i64)> = sqlx::query_as(
            "SELECT emoji, count FROM imported_reactions WHERE message_id = ? ORDER BY position, emoji",
        )
        .bind(message)
        .fetch_all(&mut *tx)
        .await?;
        let members: Vec<(String, i64)> = sqlx::query_as(
            "SELECT emoji, COUNT(*) FROM discord_link_reactors WHERE message_id = ? GROUP BY emoji",
        )
        .bind(message)
        .fetch_all(&mut *tx)
        .await?;
        let named = |emoji: &str| {
            let of = members.iter().find(|(known, _)| known == emoji);
            of.map_or(0, |(_, count)| *count)
        };
        let now: Vec<(&str, i64)> = counts
            .iter()
            .map(|(emoji, count)| (emoji.as_str(), count - named(emoji)))
            .filter(|(_, count)| *count > 0)
            .collect();
        let is_same = before.len() == now.len()
            && before
                .iter()
                .all(|(emoji, count)| now.contains(&(emoji.as_str(), *count)));
        if is_same {
            return Ok(false);
        }
        sqlx::query("DELETE FROM imported_reactions WHERE message_id = ?")
            .bind(message)
            .execute(&mut *tx)
            .await?;
        for (position, (emoji, count)) in now.into_iter().enumerate() {
            sqlx::query(
                "INSERT INTO imported_reactions (message_id, emoji, count, position)
                 SELECT id, ?2, ?3, ?4 FROM messages WHERE id = ?1 AND deleted_at IS NULL",
            )
            .bind(message)
            .bind(emoji)
            .bind(count)
            .bind(position as i64)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(true)
    }

    /// The votes Discord has for each answer of a poll. True when they were different.
    pub(crate) async fn set_discord_votes(
        &self,
        message: MessageId,
        votes: &[i64],
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let mut is_changed = false;
        for (position, count) in votes.iter().enumerate() {
            let sql = match *count > 0 {
                true => {
                    "INSERT INTO imported_poll_votes (message_id, position, count)
                     SELECT message_id, position, ?3 FROM poll_options WHERE message_id = ?1 AND position = ?2
                     ON CONFLICT DO UPDATE SET count = excluded.count WHERE count != excluded.count"
                }
                false => {
                    "DELETE FROM imported_poll_votes WHERE message_id = ?1 AND position = ?2 AND ?3 <= 0"
                }
            };
            let done = sqlx::query(sql)
                .bind(message)
                .bind(position as i64)
                .bind(count)
                .execute(&mut *tx)
                .await?;
            is_changed |= done.rows_affected() > 0;
        }
        tx.commit().await?;
        Ok(is_changed)
    }

    /// A moderator there took reactions off: all of them, or those with one emoji.
    pub(crate) async fn clear_reactions_from_discord(
        &self,
        message: MessageId,
        emoji: Option<&str>,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for table in [
            "discord_link_marks",
            "discord_link_reactors",
            "imported_reactions",
            "reactions",
        ] {
            let sql =
                format!("DELETE FROM {table} WHERE message_id = ?1 AND (?2 IS NULL OR emoji = ?2)");
            sqlx::query(sqlx::AssertSqlSafe(sql))
                .bind(message)
                .bind(emoji)
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(())
    }
}

/// A member who reacts on both sides is one person: here they count once.
async fn react_as(
    conn: &mut SqliteConnection,
    reacted: &Reacted<'_>,
    member: UserId,
) -> anyhow::Result<bool> {
    let Reacted { message, emoji, .. } = *reacted;
    if reacted.is_on {
        let added = !reacted.is_barred
            && sqlx::query(
                "INSERT OR IGNORE INTO reactions (message_id, user_id, emoji, created_at) VALUES (?, ?, ?, ?)",
            )
            .bind(message)
            .bind(member)
            .bind(emoji)
            .bind(now_ms())
            .execute(&mut *conn)
            .await?
            .rows_affected()
                == 1;
        sqlx::query(
            "INSERT OR IGNORE INTO discord_link_reactors (message_id, emoji, user_id, was_here) VALUES (?, ?, ?, ?)",
        )
        .bind(message)
        .bind(emoji)
        .bind(member)
        .bind(!added)
        .execute(&mut *conn)
        .await?;
        return Ok(added);
    }
    let was_here: Option<bool> = sqlx::query_scalar(
        "DELETE FROM discord_link_reactors WHERE message_id = ? AND emoji = ? AND user_id = ? RETURNING was_here",
    )
    .bind(message)
    .bind(emoji)
    .bind(member)
    .fetch_optional(&mut *conn)
    .await?;
    match was_here {
        Some(true) => Ok(false),
        Some(false) => {
            sqlx::query("DELETE FROM reactions WHERE message_id = ? AND user_id = ? AND emoji = ?")
                .bind(message)
                .bind(member)
                .bind(emoji)
                .execute(&mut *conn)
                .await?;
            Ok(true)
        }
        // From before the link, when it was only counted.
        None if reacted.is_counted => Ok(false),
        None => count_one(conn, reacted).await,
    }
}

async fn count_one(conn: &mut SqliteConnection, reacted: &Reacted<'_>) -> anyhow::Result<bool> {
    let Reacted { message, emoji, .. } = *reacted;
    let done = match reacted.is_on {
        true => {
            sqlx::query(
                "INSERT INTO imported_reactions (message_id, emoji, count, position)
                 SELECT ?1, ?2, 1, COALESCE(MAX(position), -1) + 1 FROM imported_reactions WHERE message_id = ?1
                 ON CONFLICT DO UPDATE SET count = count + 1",
            )
            .bind(message)
            .bind(emoji)
            .execute(&mut *conn)
            .await?
        }
        false => {
            let last = sqlx::query(
                "DELETE FROM imported_reactions WHERE message_id = ? AND emoji = ? AND count = 1",
            )
            .bind(message)
            .bind(emoji)
            .execute(&mut *conn)
            .await?;
            if last.rows_affected() == 1 {
                return Ok(true);
            }
            sqlx::query("UPDATE imported_reactions SET count = count - 1 WHERE message_id = ? AND emoji = ?")
                .bind(message)
                .bind(emoji)
                .execute(&mut *conn)
                .await?
        }
    };
    Ok(done.rows_affected() > 0)
}
