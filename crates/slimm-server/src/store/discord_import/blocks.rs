// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! People who do not want to be here: a mark that recognises them without naming them.

use std::borrow::Cow;
use std::collections::{HashMap, HashSet};

use hmac::{Hmac, Mac};
use sha2::Sha256;
use slimm_discord::ids::Snowflake;
use sqlx::{QueryBuilder, SqliteConnection};

use super::claim_codes::forget_codes;
use super::from_column;
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{Store, Turn, now_ms};

/// Numbers of people are as long as this at least: Discord began in 2015.
const SHORTEST_ID: usize = 15;

/// Recognises an id again without keeping it.
pub(crate) fn person_tag(key: &[u8; 32], id: Snowflake) -> Vec<u8> {
    let mut mac = Hmac::<Sha256>::new_from_slice(key).expect("any key length works");
    mac.update(b"blocked-person");
    mac.update(&id.0.to_be_bytes());
    mac.finalize().into_bytes().to_vec()
}

/// Which of these people asked to be left out.
pub(super) async fn blocked_among(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    ids: impl Iterator<Item = Snowflake>,
) -> anyhow::Result<HashSet<Snowflake>> {
    let mut by_tag: HashMap<Vec<u8>, Snowflake> = ids.map(|id| (person_tag(key, id), id)).collect();
    if by_tag.is_empty() {
        return Ok(HashSet::new());
    }
    let mut query = QueryBuilder::new("SELECT tag FROM imported_people_blocked WHERE tag IN (");
    let mut list = query.separated(", ");
    for tag in by_tag.keys() {
        list.push_bind(tag.clone());
    }
    query.push(")");
    let found: Vec<Vec<u8>> = query.build_query_scalar().fetch_all(&mut *conn).await?;
    Ok(found.iter().filter_map(|tag| by_tag.remove(tag)).collect())
}

/// Everybody who asked to be left out, known by a keyed hash alone.
pub(super) struct LeftOut<'a> {
    key: &'a [u8; 32],
    tags: HashSet<Vec<u8>>,
}

impl<'a> LeftOut<'a> {
    pub async fn read(conn: &mut SqliteConnection, key: &'a [u8; 32]) -> anyhow::Result<Self> {
        let tags: Vec<Vec<u8>> = sqlx::query_scalar("SELECT tag FROM imported_people_blocked")
            .fetch_all(conn)
            .await?;
        let tags = tags.into_iter().collect();
        Ok(Self { key, tags })
    }

    /// Something Discord sent, with their numbers made zero wherever they stand.
    pub fn out_of<'t>(&self, text: &'t str) -> Cow<'t, str> {
        if self.tags.is_empty() {
            return Cow::Borrowed(text);
        }
        let mut out = String::new();
        let mut copied = 0;
        let mut at = 0;
        for run in text.split(|c: char| !c.is_ascii_digit()) {
            let id = Some(run).filter(|run| run.len() >= SHORTEST_ID);
            let id = id.and_then(|run| run.parse().ok()).map(Snowflake);
            if id.is_some_and(|id| self.tags.contains(&person_tag(self.key, id))) {
                out.push_str(&text[copied..at]);
                out.push('0');
                copied = at + run.len();
            }
            at += run.len();
            at += text[at..].chars().next().map_or(0, char::len_utf8);
        }
        match copied {
            0 => Cow::Borrowed(text),
            _ => Cow::Owned(out + &text[copied..]),
        }
    }
}

/// Everybody on Discord an account stands for: who it was made for, or who linked theirs.
pub(crate) async fn discord_ids_of(
    conn: &mut SqliteConnection,
    user: UserId,
) -> anyhow::Result<Vec<Snowflake>> {
    let ids: Vec<i64> = sqlx::query_scalar(
        "SELECT snowflake FROM imported_people WHERE user_id = ?1
         UNION SELECT CAST(external_id AS INTEGER) FROM linked_accounts WHERE user_id = ?1 AND provider = 'discord'
         UNION SELECT snowflake FROM discord_vouched WHERE user_id = ?1
         UNION SELECT snowflake FROM discord_id_overrides WHERE kind = 4 AND id = ?1",
    )
    .bind(user)
    .fetch_all(&mut *conn)
    .await?;
    Ok(ids.into_iter().map(from_column).collect())
}

/// Keeps a later copy from bringing somebody back.
pub(crate) async fn block_people(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    ids: &[Snowflake],
) -> anyhow::Result<()> {
    for id in ids {
        sqlx::query("INSERT INTO imported_people_blocked (tag, created_at) VALUES (?, ?) ON CONFLICT DO NOTHING")
            .bind(person_tag(key, *id))
            .bind(now_ms())
            .execute(&mut *conn)
            .await?;
    }
    Ok(())
}

impl Store {
    pub(crate) async fn blocked_people(&self) -> anyhow::Result<HashSet<Vec<u8>>> {
        let tags: Vec<Vec<u8>> = sqlx::query_scalar("SELECT tag FROM imported_people_blocked")
            .fetch_all(&self.pool)
            .await?;
        Ok(tags.into_iter().collect())
    }

    /// Marks an imported person for removal. False when the account is not one.
    pub(crate) async fn block_imported_person(
        &self,
        Turn { mut tx, .. }: Turn,
        user: UserId,
    ) -> anyhow::Result<bool> {
        let key = self.discord_key().await?;
        let is_imported: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_people p JOIN users u ON u.id = p.user_id
                             WHERE p.user_id = ? AND u.is_webhook = 1 AND u.deleted_at IS NULL)",
        )
        .bind(user)
        .fetch_one(&mut *tx)
        .await?;
        if !is_imported {
            // Asked again after it was done, the answer is the same.
            let is_gone: Option<i64> = sqlx::query_scalar(
                "SELECT 1 FROM users WHERE id = ? AND is_webhook = 1 AND deleted_at IS NOT NULL",
            )
            .bind(user)
            .fetch_optional(&mut *tx)
            .await?;
            return Ok(is_gone.is_some());
        }
        let ids = discord_ids_of(&mut tx, user).await?;
        block_people(&mut tx, &key, &ids).await?;
        for id in ids {
            forget_codes(&mut tx, Some(id)).await?;
        }
        tx.commit().await?;
        Ok(true)
    }

    /// Accounts that stand for somebody who asked to be removed.
    pub(crate) async fn blocked_imported_accounts(&self) -> anyhow::Result<Vec<UserId>> {
        let blocked = self.blocked_people().await?;
        if blocked.is_empty() {
            return Ok(Vec::new());
        }
        let key = self.discord_key().await?;
        let people: Vec<(i64, UserId)> = sqlx::query_as(
            "SELECT p.snowflake, p.user_id FROM imported_people p JOIN users u ON u.id = p.user_id
              WHERE u.is_webhook = 1 AND u.deleted_at IS NULL",
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(people
            .into_iter()
            .filter(|(id, _)| blocked.contains(&person_tag(&key, from_column(*id))))
            .map(|(_, user)| user)
            .collect())
    }

    pub(crate) async fn some_messages_of(
        &self,
        user: UserId,
    ) -> anyhow::Result<Vec<(ChannelId, MessageId)>> {
        Ok(sqlx::query_as(
            "SELECT channel_id, id FROM messages WHERE author_id = ? AND deleted_at IS NULL LIMIT 200",
        )
        .bind(user)
        .fetch_all(&self.pool)
        .await?)
    }

    /// The number of somebody who was removed, out of the texts of others as Discord sent them.
    pub(crate) async fn forget_discord_mentions_of(&self, user: UserId) -> anyhow::Result<()> {
        let mut conn = self.pool.acquire().await?;
        let ids = discord_ids_of(&mut conn, user).await?;
        drop(conn);
        for id in ids {
            let id = id.to_string();
            // Topics name people, and a channel says who opened it and who may see it.
            sqlx::query(
                "UPDATE discord_channels SET raw = replace(raw, ?1, '0') WHERE instr(raw, ?1) > 0",
            )
            .bind(&id)
            .execute(&self.pool)
            .await?;
            loop {
                let found: Vec<MessageId> = sqlx::query_scalar(
                    "SELECT message_id FROM imported_message_extras WHERE instr(body, ?) > 0 LIMIT 200",
                )
                .bind(&id)
                .fetch_all(&self.pool)
                .await?;
                if found.is_empty() {
                    break;
                }
                let mut tx = self.begin_write().await?;
                for message in found {
                    sqlx::query("UPDATE imported_message_extras SET body = replace(body, ?, '0') WHERE message_id = ?")
                        .bind(&id)
                        .bind(message)
                        .execute(&mut *tx)
                        .await?;
                }
                tx.commit().await?;
            }
        }
        Ok(())
    }

    /// A deleted message keeps its text for moderators; one that was erased does not.
    pub(crate) async fn empty_deleted_messages_of(&self, user: UserId) -> anyhow::Result<()> {
        loop {
            let mut tx = self.begin_write().await?;
            let emptied = sqlx::query(
                "UPDATE messages SET content = '' WHERE id IN
                   (SELECT id FROM messages WHERE author_id = ? AND deleted_at IS NOT NULL AND content != '' LIMIT 500)",
            )
            .bind(user)
            .execute(&mut *tx)
            .await?
            .rows_affected();
            tx.commit().await?;
            if emptied == 0 {
                return Ok(());
            }
        }
    }
}
