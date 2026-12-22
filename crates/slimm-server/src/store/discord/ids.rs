// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which number stands for which object. The rule is `slimm_discord::ids`; the table holds
//! the exceptions, and an exception is only ever added, never changed.
//!
//! A message's id comes from its sender, so its number is settled with the message itself
//! ([`settle_message`]): one that is taken, or says another time than the message has, gets
//! a number of the server's own. Everything else is settled when its number is first asked for.

use std::collections::HashMap;
use std::sync::{Mutex, OnceLock, PoisonError};

use slimm_discord::ids::{EPOCH_MS, Kind, Snowflake};
use sqlx::SqliteConnection;
use uuid::Uuid;

use crate::ids::MessageId;
use crate::store::{Store, now_ms};

/// How many numbers are kept in memory, twice over. One that is not is read again.
const REMEMBERED: usize = 16 * 1024;
/// How many numbers are tried for an id that needs one of its own. They are random, so the
/// second try is already rare.
const TRIES: usize = 16;
/// How far a sender's clock may be off before the time in an id is not believed.
const SKEW_MS: u64 = 5 * 60 * 1000;
/// More ids than this in one millisecond are no accident; the rest get their own numbers.
const CROWD: i64 = 64;
/// How long a deleted message keeps its number, for bots that are still to hear of it.
const DELETED_KEPT_MS: i64 = 60 * 60 * 1000;

/// Numbers asked for lately. They never change, so an entry is never wrong.
#[derive(Default)]
pub(in crate::store) struct Numbers {
    known: Mutex<[HashMap<(Kind, Uuid), Snowflake>; 2]>,
    /// There is one everyone role for good, once there is one.
    everyone: OnceLock<Uuid>,
}

impl Numbers {
    fn get(&self, key: (Kind, Uuid)) -> Option<Snowflake> {
        let mut both = self.known.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(found) = both[0].get(&key) {
            return Some(*found);
        }
        let found = both[1].remove(&key)?;
        keep(&mut both, key, found);
        Some(found)
    }

    fn put(&self, key: (Kind, Uuid), number: Snowflake) {
        let mut both = self.known.lock().unwrap_or_else(PoisonError::into_inner);
        keep(&mut both, key, number);
    }
}

/// The older half is dropped when the newer one is full.
fn keep(both: &mut [HashMap<(Kind, Uuid), Snowflake>; 2], key: (Kind, Uuid), number: Snowflake) {
    if both[0].len() >= REMEMBERED {
        both[1] = std::mem::take(&mut both[0]);
    }
    both[0].insert(key, number);
}

/// The statement that lists a kind's ids in a range; `None` for a kind without rows of its own.
fn range_sql(kind: Kind) -> Option<&'static str> {
    Some(match kind {
        Kind::Channel => {
            "SELECT id FROM channels WHERE id BETWEEN ?1 AND ?2
             UNION ALL SELECT id FROM channel_categories WHERE id BETWEEN ?1 AND ?2 ORDER BY id"
        }
        Kind::Message => "SELECT id FROM messages WHERE id BETWEEN ? AND ? ORDER BY id",
        Kind::User => "SELECT id FROM users WHERE id BETWEEN ? AND ? ORDER BY id",
        Kind::Role => "SELECT id FROM roles WHERE id BETWEEN ? AND ? ORDER BY id",
        Kind::Emoji => "SELECT id FROM custom_emoji WHERE id BETWEEN ? AND ? ORDER BY id",
        Kind::Webhook => "SELECT id FROM webhooks WHERE id BETWEEN ? AND ? ORDER BY id",
        Kind::Command => "SELECT id FROM discord_commands WHERE id BETWEEN ? AND ? ORDER BY id",
        Kind::Guild | Kind::Attachment | Kind::Interaction | Kind::Sticker => return None,
    })
}

async fn override_of(
    conn: &mut SqliteConnection,
    kind: Kind,
    id: Uuid,
) -> anyhow::Result<Option<Snowflake>> {
    let sql = "SELECT snowflake FROM discord_id_overrides WHERE kind = ? AND id = ?";
    let found: Option<i64> = sqlx::query_scalar(sql)
        .bind(kind as i64)
        .bind(id)
        .fetch_optional(conn)
        .await?;
    Ok(found.map(|number| Snowflake(number.cast_unsigned())))
}

async fn override_at(
    conn: &mut SqliteConnection,
    kind: Kind,
    number: Snowflake,
) -> anyhow::Result<Option<Uuid>> {
    let sql = "SELECT id FROM discord_id_overrides WHERE kind = ? AND snowflake = ?";
    Ok(sqlx::query_scalar(sql)
        .bind(kind as i64)
        .bind(number.0.cast_signed())
        .fetch_optional(conn)
        .await?)
}

/// What `number` names. Of rows that share it by the rule the oldest id without a number of
/// its own has it, and that can only ever be one that had it before.
async fn holder(
    conn: &mut SqliteConnection,
    kind: Kind,
    number: Snowflake,
) -> anyhow::Result<Option<Uuid>> {
    if let Some(id) = override_at(conn, kind, number).await? {
        return Ok(Some(id));
    }
    let Some(sql) = range_sql(kind) else {
        return Ok(None);
    };
    let (low, high) = number.uuid_range();
    let near: Vec<Uuid> = sqlx::query_scalar(sql)
        .bind(low)
        .bind(high)
        .fetch_all(&mut *conn)
        .await?;
    for id in near {
        if Snowflake::from_uuid(id) == Some(number) && override_of(conn, kind, id).await?.is_none()
        {
            return Ok(Some(id));
        }
    }
    Ok(None)
}

/// The number `id` has already, if nothing has to be written for it.
async fn settled(
    conn: &mut SqliteConnection,
    kind: Kind,
    id: Uuid,
) -> anyhow::Result<Option<Snowflake>> {
    if let Some(own) = override_of(conn, kind, id).await? {
        return Ok(Some(own));
    }
    let Some(by_rule) = Snowflake::from_uuid(id) else {
        return Ok(None);
    };
    let other = holder(conn, kind, by_rule).await?;
    Ok(other.is_none_or(|other| other == id).then_some(by_rule))
}

/// Stores a number of the server's choosing from the moment `unix_ms`.
async fn assign(
    conn: &mut SqliteConnection,
    kind: Kind,
    id: Uuid,
    unix_ms: i64,
) -> anyhow::Result<Snowflake> {
    let since = u64::try_from(unix_ms).unwrap_or(0).saturating_sub(EPOCH_MS);
    for _ in 0..TRIES {
        let random = Uuid::now_v7().as_u128() as u64 & 0x3F_FFFF;
        let number = Snowflake((since << 22) | random);
        if is_free(conn, kind, number, id).await? && add(conn, kind, number, id).await? {
            return Ok(number);
        }
    }
    anyhow::bail!("no free snowflake for {id}")
}

/// False when the number or the object has one already.
async fn add(
    conn: &mut SqliteConnection,
    kind: Kind,
    number: Snowflake,
    id: Uuid,
) -> anyhow::Result<bool> {
    let sql = "INSERT OR IGNORE INTO discord_id_overrides (kind, snowflake, id) VALUES (?, ?, ?)";
    let done = sqlx::query(sql)
        .bind(kind as i64)
        .bind(number.0.cast_signed())
        .bind(id)
        .execute(conn)
        .await?;
    Ok(done.rows_affected() == 1)
}

/// Whether no other object has `number`. A thread answers to its first message's, so messages
/// and channels must not meet either.
async fn is_free(
    conn: &mut SqliteConnection,
    kind: Kind,
    number: Snowflake,
    id: Uuid,
) -> anyhow::Result<bool> {
    let kinds: &[Kind] = match kind {
        Kind::Message | Kind::Channel => &[Kind::Message, Kind::Channel],
        _ => &[kind],
    };
    let (low, high) = number.uuid_range();
    for kind in kinds {
        if override_at(conn, *kind, number).await?.is_some() {
            return Ok(false);
        }
        let Some(sql) = range_sql(*kind) else {
            continue;
        };
        let near: Vec<Uuid> =
            sqlx::query_scalar(sqlx::AssertSqlSafe(format!("{sql} LIMIT {CROWD}")))
                .bind(low)
                .bind(high)
                .fetch_all(&mut *conn)
                .await?;
        let same = |one: &Uuid| *one != id && Snowflake::from_uuid(*one) == Some(number);
        if near.len() as i64 >= CROWD || near.iter().any(same) {
            return Ok(false);
        }
    }
    Ok(true)
}

/// Gives a message being stored a number of its own, if the one its id spells is not good.
pub(in crate::store) async fn settle_message(
    conn: &mut SqliteConnection,
    id: MessageId,
    created_at: i64,
) -> anyhow::Result<()> {
    let created = u64::try_from(created_at).unwrap_or(0);
    if let Some(by_rule) = Snowflake::from_uuid(id.0)
        && by_rule.unix_ms().abs_diff(created) <= SKEW_MS
        && is_free(conn, Kind::Message, by_rule, id.0).await?
    {
        return Ok(());
    }
    assign(conn, Kind::Message, id.0, created_at).await?;
    Ok(())
}

impl Store {
    /// The number `id` goes by, for good.
    pub async fn discord_number(&self, kind: Kind, id: Uuid) -> anyhow::Result<Snowflake> {
        if let Some(known) = self.discord_numbers.get((kind, id)) {
            return Ok(known);
        }
        let mut conn = self.pool.acquire().await?;
        let known = settled(&mut conn, kind, id).await?;
        drop(conn);
        let number = match known {
            Some(known) => known,
            None => {
                let mut tx = self.begin_write().await?;
                // Asked again where nobody else can write: another session may have been first.
                let number = match settled(&mut tx, kind, id).await? {
                    Some(known) => known,
                    None => assign(&mut tx, kind, id, now_ms()).await?,
                };
                tx.commit().await?;
                number
            }
        };
        self.discord_numbers.put((kind, id), number);
        Ok(number)
    }

    /// The number of a channel, or for a thread that of the message it hangs off.
    pub async fn discord_channel_number(&self, id: Uuid) -> anyhow::Result<Snowflake> {
        let key = (Kind::Channel, id);
        if let Some(known) = self.discord_numbers.get(key) {
            return Ok(known);
        }
        let Some(parent) = self.parent_message_of(id).await? else {
            return self.discord_number(Kind::Channel, id).await;
        };
        let number = self.discord_number(Kind::Message, parent).await?;
        self.discord_numbers.put(key, number);
        Ok(number)
    }

    /// The object a number names.
    pub async fn discord_object(
        &self,
        kind: Kind,
        number: Snowflake,
    ) -> anyhow::Result<Option<Uuid>> {
        let mut conn = self.pool.acquire().await?;
        holder(&mut conn, kind, number).await
    }

    /// Gives `id` this number before anybody was told another. False when the number is taken
    /// or `id` already has one of its own.
    pub async fn set_discord_override(
        &self,
        kind: Kind,
        number: Snowflake,
        id: Uuid,
    ) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        if override_of(&mut tx, kind, id).await? == Some(number) {
            return Ok(true);
        }
        let added =
            is_free(&mut tx, kind, number, id).await? && add(&mut tx, kind, number, id).await?;
        tx.commit().await?;
        if added {
            self.discord_numbers.put((kind, id), number);
        }
        Ok(added)
    }

    /// Drops the numbers of messages deleted a while ago that nothing points to any more.
    pub async fn sweep_discord_numbers(&self) -> anyhow::Result<u64> {
        let gone = sqlx::query(
            "DELETE FROM discord_id_overrides WHERE kind = ?1 AND id IN (
                 SELECT o.id FROM discord_id_overrides o JOIN messages m ON m.id = o.id
                 WHERE o.kind = ?1 AND m.deleted_at < ?2
                   AND NOT EXISTS (SELECT 1 FROM messages r
                                   WHERE r.reply_to_id = m.id AND r.deleted_at IS NULL)
                   AND NOT EXISTS (SELECT 1 FROM channels c WHERE c.parent_message_id = m.id))",
        )
        .bind(Kind::Message as i64)
        .bind(now_ms() - DELETED_KEPT_MS)
        .execute(&self.pool)
        .await?;
        Ok(gone.rows_affected())
    }

    /// The live thread opened on message `parent`.
    pub async fn thread_of_message(&self, parent: Uuid) -> anyhow::Result<Option<Uuid>> {
        Ok(sqlx::query_scalar(
            "SELECT id FROM channels WHERE parent_message_id = ? AND deleted_at IS NULL",
        )
        .bind(parent)
        .fetch_optional(&self.pool)
        .await?)
    }

    /// The message each of these channels hangs off, deleted channels included.
    pub async fn parent_message_of(&self, channel: Uuid) -> anyhow::Result<Option<Uuid>> {
        let parent: Option<Option<Uuid>> =
            sqlx::query_scalar("SELECT parent_message_id FROM channels WHERE id = ?")
                .bind(channel)
                .fetch_optional(&self.pool)
                .await?;
        Ok(parent.flatten())
    }

    /// The everyone role, whose number is the server's. `None` until the Space is claimed.
    pub async fn everyone_role_id(&self) -> anyhow::Result<Option<Uuid>> {
        if let Some(known) = self.discord_numbers.everyone.get() {
            return Ok(Some(*known));
        }
        let found: Option<Uuid> = sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1")
            .fetch_optional(&self.pool)
            .await?;
        if let Some(found) = found {
            let _ = self.discord_numbers.everyone.set(found);
        }
        Ok(found)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn what_is_remembered_stays_bounded_and_right() {
        let numbers = Numbers::default();
        let key = |n: usize| (Kind::Message, Uuid::from_u128(n as u128));
        for n in 0..REMEMBERED * 5 {
            numbers.put(key(n), Snowflake(n as u64));
            assert_eq!(numbers.get(key(0)), Some(Snowflake(0)), "used all along");
        }
        assert_eq!(numbers.get(key(1)), None);
        let both = numbers.known.lock().unwrap();
        assert!(both[0].len() + both[1].len() <= 2 * REMEMBERED);
    }
}
