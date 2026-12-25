// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which number stands for which object. The rule is `slimm_discord::ids`; the table holds
//! the exceptions.
//!
//! Where a client may choose the id, the number is settled in the transaction that stores the
//! row ([`settle_number`]): one that is taken, or says another time than the row has, gets a
//! number of the server's own. `tests/it_infra/numbered_tables_gate.rs` names those tables.
//! Everything else is settled when its number is first asked for.
//!
//! An exception stays for good, also when its object is gone. Dropping it would hand the number
//! its id spells to a row that never had it, and a deleted message's row stays anyway. The one
//! that goes is a person's who deletes their account: it says who they are on Discord. Nobody
//! else can come by it that way, because the server makes the ids of people.
//!
//! A number changes in two cases only: the server's at its first copy, and a person's who links
//! their Discord account ([`Store::pass_discord_number`]). After either,
//! `AppState::discord_renumbered` has to be called.

use std::collections::HashMap;
use std::sync::{Mutex, MutexGuard, OnceLock, PoisonError};

use slimm_discord::ids::{EPOCH_MS, Kind, Snowflake};
use sqlx::SqliteConnection;
use uuid::Uuid;

use crate::store::discord_import::is_still_linked;
use crate::store::{Store, now_ms};

/// How many numbers are kept in memory, twice over. One that is not is read again.
const REMEMBERED: usize = 16 * 1024;
/// How many numbers are tried for an id that needs one of its own, each a millisecond after
/// the one before. They are random, so the second try is already rare.
const TRIES: u64 = 16;
/// How far a sender's clock may be off before the time in an id is not believed.
const SKEW_MS: u64 = 5 * 60 * 1000;
/// More ids than this in one millisecond are no accident; the rest get their own numbers.
const CROWD: i64 = 64;

/// Numbers asked for lately, in two halves.
#[derive(Default)]
struct Known {
    halves: [HashMap<(Kind, Uuid), Snowflake>; 2],
    /// How often all of it was forgotten.
    forgotten: u64,
}

#[derive(Default)]
pub(in crate::store) struct Numbers {
    known: Mutex<Known>,
    /// There is one everyone role for good, once there is one.
    everyone: OnceLock<Uuid>,
}

impl Numbers {
    fn get(&self, key: (Kind, Uuid)) -> Option<Snowflake> {
        let mut known = self.known();
        if let Some(found) = known.halves[0].get(&key) {
            return Some(*found);
        }
        let found = known.halves[1].remove(&key)?;
        keep(&mut known.halves, key, found);
        Some(found)
    }

    fn known(&self) -> MutexGuard<'_, Known> {
        self.known.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// To be asked before a number is read, for [`Self::put`].
    fn forgotten(&self) -> u64 {
        self.known().forgotten
    }

    /// Remembers a number, unless all were forgotten since it was read: it may be an old one.
    fn put(&self, key: (Kind, Uuid), number: Snowflake, forgotten: u64) {
        let mut known = self.known();
        if known.forgotten == forgotten {
            keep(&mut known.halves, key, number);
        }
    }

    fn forget(&self) {
        let mut known = self.known();
        known.halves = Default::default();
        known.forgotten += 1;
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
        Kind::Message => "SELECT id FROM messages WHERE id BETWEEN ?1 AND ?2 ORDER BY id",
        Kind::User => "SELECT id FROM users WHERE id BETWEEN ?1 AND ?2 ORDER BY id",
        Kind::Role => "SELECT id FROM roles WHERE id BETWEEN ?1 AND ?2 ORDER BY id",
        Kind::Emoji => "SELECT id FROM custom_emoji WHERE id BETWEEN ?1 AND ?2 ORDER BY id",
        Kind::Webhook => {
            "SELECT id FROM webhooks WHERE id BETWEEN ?1 AND ?2
             UNION ALL SELECT webhook_id FROM retired_webhooks
             WHERE webhook_id BETWEEN ?1 AND ?2 ORDER BY id"
        }
        Kind::Command => "SELECT id FROM discord_commands WHERE id BETWEEN ?1 AND ?2 ORDER BY id",
        Kind::Sound => "SELECT id FROM soundboard_clips WHERE id BETWEEN ?1 AND ?2 ORDER BY id",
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

/// What `number` names. Of rows that share it by the rule, all but one have a number of their
/// own, since [`settle_number`] gives it to each one stored after the first, and the places
/// and roles from before that got theirs at the update (`old_twins`). Only messages from
/// before can be two without one, and there the smaller id has it, for good: no row stored
/// since can come in below them.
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

/// The account whose number `user` goes by. For one that was copied from Discord and claimed
/// since, that is the member who claimed it, for as long as messages still name the copy.
async fn account_behind(conn: &mut SqliteConnection, user: Uuid) -> anyhow::Result<Uuid> {
    let sql = "SELECT user_id FROM imported_people_claims WHERE imported_id = ?";
    let member: Option<Uuid> = sqlx::query_scalar(sql)
        .bind(user)
        .fetch_optional(&mut *conn)
        .await?;
    Ok(match member {
        // After they took the link back, new words of that person are not theirs.
        Some(member) if is_still_linked(conn, user, member).await? => member,
        _ => user,
    })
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
    // A thread answers to its first message's number, so a channel's is no good for a message.
    if kind == Kind::Message && holder(conn, Kind::Channel, by_rule).await?.is_some() {
        return Ok(None);
    }
    let other = holder(conn, kind, by_rule).await?;
    Ok(other.is_none_or(|other| other == id).then_some(by_rule))
}

/// Stores a number of the server's choosing from the moment `unix_ms`, or right after it: in
/// one millisecond there may be no more to be had.
pub(super) async fn assign(
    conn: &mut SqliteConnection,
    kind: Kind,
    id: Uuid,
    unix_ms: i64,
) -> anyhow::Result<Snowflake> {
    let since = u64::try_from(unix_ms).unwrap_or(0).saturating_sub(EPOCH_MS);
    for later in 0..TRIES {
        let random = Uuid::now_v7().as_u128() as u64 & 0x3F_FFFF;
        let number = Snowflake(((since + later) << 22) | random);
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
/// and channels must not meet either, not even when a client gave both the same id.
/// Asked in one statement, because every message that is sent asks it.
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
    // A number given apart from the rule comes back as of no kind: it is taken, whoever has it.
    let mut sql = String::from(
        "SELECT NULL, id FROM discord_id_overrides WHERE kind IN (?3, ?4) AND snowflake = ?5",
    );
    for other in kinds {
        if let Some(range) = range_sql(*other) {
            let other = *other as i64;
            sql += &format!(" UNION ALL SELECT {other}, id FROM ({range} LIMIT {CROWD})");
        }
    }
    let (low, high) = number.uuid_range();
    let near: Vec<(Option<i64>, Uuid)> = sqlx::query_as(sqlx::AssertSqlSafe(sql))
        .bind(low)
        .bind(high)
        .bind(kinds[0] as i64)
        .bind(kinds[kinds.len() - 1] as i64)
        .bind(number.0.cast_signed())
        .fetch_all(conn)
        .await?;
    let itself = (Some(kind as i64), id);
    let same = |one: &(Option<i64>, Uuid)| {
        one.0.is_none() || *one != itself && Snowflake::from_uuid(one.1) == Some(number)
    };
    let is_crowd = |of: &Kind| {
        let of = Some(*of as i64);
        near.iter().filter(|one| one.0 == of).count() as i64 >= CROWD
    };
    Ok(!near.iter().any(same) && !kinds.iter().any(is_crowd))
}

/// Gives a row being stored a number of its own, if the one its id spells is not good. Every
/// insert whose id a client may choose calls this in the same transaction.
pub(in crate::store) async fn settle_number(
    conn: &mut SqliteConnection,
    kind: Kind,
    id: Uuid,
    created_at: i64,
) -> anyhow::Result<()> {
    let created = u64::try_from(created_at).unwrap_or(0);
    if let Some(by_rule) = Snowflake::from_uuid(id)
        && by_rule.unix_ms().abs_diff(created) <= SKEW_MS
        && is_free(conn, kind, by_rule, id).await?
    {
        return Ok(());
    }
    assign(conn, kind, id, created_at).await?;
    Ok(())
}

impl Store {
    /// The number `id` goes by.
    pub async fn discord_number(&self, kind: Kind, id: Uuid) -> anyhow::Result<Snowflake> {
        if let Some(known) = self.discord_numbers.get((kind, id)) {
            return Ok(known);
        }
        let forgotten = self.discord_numbers.forgotten();
        let key = (kind, id);
        let mut conn = self.pool.acquire().await?;
        let id = match kind {
            Kind::User => account_behind(&mut conn, id).await?,
            _ => id,
        };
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
        self.discord_numbers.put(key, number, forgotten);
        Ok(number)
    }

    /// The number of a channel, or for a thread that of the message it hangs off. A copied
    /// thread has one written down: its first message may have been made here.
    pub async fn discord_channel_number(&self, id: Uuid) -> anyhow::Result<Snowflake> {
        let key = (Kind::Channel, id);
        if let Some(known) = self.discord_numbers.get(key) {
            return Ok(known);
        }
        let forgotten = self.discord_numbers.forgotten();
        let mut conn = self.pool.acquire().await?;
        let own = override_of(&mut conn, Kind::Channel, id).await?;
        drop(conn);
        let number = match own {
            Some(own) => own,
            None => match self.parent_message_of(id).await? {
                Some(parent) => self.discord_number(Kind::Message, parent).await?,
                None => return self.discord_number(Kind::Channel, id).await,
            },
        };
        self.discord_numbers.put(key, number, forgotten);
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
        let forgotten = self.discord_numbers.forgotten();
        let mut tx = self.begin_write().await?;
        if override_of(&mut tx, kind, id).await? == Some(number) {
            return Ok(true);
        }
        let added =
            is_free(&mut tx, kind, number, id).await? && add(&mut tx, kind, number, id).await?;
        tx.commit().await?;
        if added {
            self.discord_numbers.put((kind, id), number, forgotten);
        }
        Ok(added)
    }

    /// Hands the Discord number of a person to `to`, in the caller's transaction, once they say
    /// that `copy` was made of them. Whoever claimed the same copy before loses it and goes by
    /// their own id again, and so does `copy`; see [`account_behind`]. The number `to` had is
    /// given up. Passing it back to `copy` undoes a claim. False, and nothing changes, when the
    /// number belongs to an account that has nothing to do with this.
    /// [`Store::forget_discord_numbers`] is due once this is committed.
    pub async fn pass_discord_number(
        conn: &mut SqliteConnection,
        number: Snowflake,
        copy: Uuid,
        to: Uuid,
    ) -> anyhow::Result<bool> {
        let kind = Kind::User;
        let claimed_by = override_at(conn, kind, number).await?;
        if claimed_by.is_none()
            && let Some(by_rule) = holder(conn, kind, number).await?
            && by_rule != copy
            && by_rule != to
        {
            return Ok(false);
        }
        sqlx::query(
            "DELETE FROM discord_id_overrides WHERE kind = ? AND (snowflake = ? OR id IN (?, ?))",
        )
        .bind(kind as i64)
        .bind(number.0.cast_signed())
        .bind(copy)
        .bind(to)
        .execute(&mut *conn)
        .await?;
        add(conn, kind, number, to).await
    }

    /// Reads every number again when it is next asked for.
    pub fn forget_discord_numbers(&self) {
        self.discord_numbers.forget();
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
            numbers.put(key(n), Snowflake(n as u64), 0);
            assert_eq!(numbers.get(key(0)), Some(Snowflake(0)), "used all along");
        }
        assert_eq!(numbers.get(key(1)), None);
        let kept: usize = numbers.known().halves.iter().map(HashMap::len).sum();
        assert!(kept <= 2 * REMEMBERED);
    }

    /// One session reads a number, it changes, and only then the first one remembers it.
    #[test]
    fn a_number_read_before_the_change_is_not_remembered_after_it() {
        let numbers = Numbers::default();
        let key = (Kind::User, Uuid::from_u128(1));
        numbers.put(key, Snowflake(1), numbers.forgotten());
        let late = numbers.forgotten();
        numbers.forget();
        assert_eq!(numbers.get(key), None);
        numbers.put(key, Snowflake(1), late);
        assert_eq!(numbers.get(key), None);
        numbers.put(key, Snowflake(2), numbers.forgotten());
        assert_eq!(numbers.get(key), Some(Snowflake(2)));
    }
}
