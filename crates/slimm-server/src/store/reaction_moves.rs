// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moving every reaction with one emoji to another key, a few at a time.
//!
//! A common emoji can have millions of reactions, and one transaction over all of them would keep
//! every other write waiting. So a rename is written down (migration 0334) and carried out in
//! short transactions, the newest messages first. A reader in between finds some messages under
//! the old key, which draws as its text. One order is finished before the next begins, and the
//! old name is not free until then, so nothing new gets a reaction that is still on its way.
//! What an emoji that was deleted leaves under its name is another matter: that joins the next
//! emoji of the name, as it did before there were such moves.

use std::time::Duration;

use super::Store;

/// Reactions one transaction moves.
const BATCH: i64 = 500;
/// Between two transactions, so that whoever waits to write gets the lock.
const PAUSE: Duration = Duration::from_millis(20);

#[derive(sqlx::FromRow)]
struct Order {
    id: i64,
    old_key: String,
    new_key: Option<String>,
    before: i64,
}

/// The key reactions with a custom emoji of this name have.
pub(super) fn key_of(name: &str) -> String {
    format!(":{name}:")
}

impl Store {
    /// Carries out what [`order_rename`] left over, until nothing is left. More than one at once
    /// is harmless: every step takes the oldest order under the write lock.
    pub async fn finish_reaction_moves(&self) -> anyhow::Result<()> {
        loop {
            let mut tx = self.begin_write().await?;
            let is_done = step(&mut tx).await?;
            tx.commit().await?;
            if is_done {
                return Ok(());
            }
            tokio::time::sleep(PAUSE).await;
        }
    }

    /// Moves the reactions of one key to another now, in the same short steps.
    pub(super) async fn move_reactions(&self, old: &str, new: &str) -> anyhow::Result<u64> {
        let mut moved = 0;
        loop {
            let mut tx = self.begin_write().await?;
            let (in_batch, is_done) = move_batch(&mut tx, old, new).await?;
            tx.commit().await?;
            moved += in_batch;
            if is_done {
                return Ok(moved);
            }
        }
    }
}

/// Whether reactions still wait to leave this name, which nothing else may take until then.
pub(super) async fn is_being_left(
    conn: &mut sqlx::SqliteConnection,
    name: &str,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM reaction_moves WHERE old_key = ?)")
        .bind(key_of(name))
        .fetch_one(conn)
        .await
}

/// Writes down that the reactions of one name belong to another now, and takes the first step.
/// Those an emoji that is gone left under the new name are dropped before. Answers whether that
/// was all; if not, the caller sees to [`Store::finish_reaction_moves`] after its commit.
pub(super) async fn order_rename(
    tx: &mut sqlx::SqliteConnection,
    (old, new): (&str, &str),
    now: i64,
) -> Result<bool, sqlx::Error> {
    let (old, new) = (key_of(old), key_of(new));
    let order = "INSERT INTO reaction_moves (old_key, new_key, before)
                 SELECT ?1, ?2, ?3 WHERE EXISTS (SELECT 1 FROM reactions WHERE emoji = ?1)
                    OR EXISTS (SELECT 1 FROM reaction_moves WHERE new_key = ?1)";
    for (from, to) in [(&new, None), (&old, Some(&new))] {
        sqlx::query(order)
            .bind(from)
            .bind(to)
            .bind(now)
            .execute(&mut *tx)
            .await?;
    }
    for _ in 0..2 {
        if step(tx).await? {
            return Ok(true);
        }
    }
    Ok(false)
}

/// Takes one step of the oldest order. Answers whether there is no order left.
async fn step(tx: &mut sqlx::SqliteConnection) -> Result<bool, sqlx::Error> {
    let oldest = "SELECT id, old_key, new_key, before FROM reaction_moves ORDER BY id LIMIT 1";
    let order: Option<Order> = sqlx::query_as(oldest).fetch_optional(&mut *tx).await?;
    let Some(order) = order else {
        return Ok(true);
    };
    let is_done = match &order.new_key {
        Some(new) => move_batch(tx, &order.old_key, new).await?.1,
        None => drop_batch(tx, &order.old_key, order.before).await?,
    };
    if !is_done {
        return Ok(false);
    }
    sqlx::query("DELETE FROM reaction_moves WHERE id = ?")
        .bind(order.id)
        .execute(&mut *tx)
        .await?;
    sqlx::query_scalar("SELECT NOT EXISTS (SELECT 1 FROM reaction_moves)")
        .fetch_one(tx)
        .await
}

/// Moves some, dropping a reactor's row that would then repeat. Answers how many were moved, and
/// whether none is left.
async fn move_batch(
    tx: &mut sqlx::SqliteConnection,
    old: &str,
    new: &str,
) -> Result<(u64, bool), sqlx::Error> {
    let repeats = "DELETE FROM reactions WHERE emoji = ?1 AND (message_id, user_id) IN (
             SELECT r.message_id, r.user_id FROM (
                 SELECT message_id, user_id FROM reactions WHERE emoji = ?1
                 ORDER BY message_id DESC, user_id DESC LIMIT ?3) r
             JOIN reactions held ON held.message_id = r.message_id AND held.user_id = r.user_id
                  AND held.emoji = ?2)";
    sqlx::query(repeats)
        .bind(old)
        .bind(new)
        .bind(BATCH)
        .execute(&mut *tx)
        .await?;
    let moves = "UPDATE OR IGNORE reactions SET emoji = ?2
                 WHERE emoji = ?1 AND (message_id, user_id) IN (
             SELECT message_id, user_id FROM reactions WHERE emoji = ?1
             ORDER BY message_id DESC, user_id DESC LIMIT ?3)";
    let moved = sqlx::query(moves)
        .bind(old)
        .bind(new)
        .bind(BATCH)
        .execute(&mut *tx)
        .await?
        .rows_affected();
    let is_done = sqlx::query_scalar("SELECT NOT EXISTS (SELECT 1 FROM reactions WHERE emoji = ?)")
        .bind(old)
        .fetch_one(tx)
        .await?;
    Ok((moved, is_done))
}

/// Drops some of those older than `before`. Answers whether none of them is left.
async fn drop_batch(
    tx: &mut sqlx::SqliteConnection,
    key: &str,
    before: i64,
) -> Result<bool, sqlx::Error> {
    let drops = "DELETE FROM reactions WHERE emoji = ?1 AND (message_id, user_id) IN (
             SELECT message_id, user_id FROM reactions WHERE emoji = ?1 AND created_at < ?2
             LIMIT ?3)";
    let dropped = sqlx::query(drops)
        .bind(key)
        .bind(before)
        .bind(BATCH)
        .execute(tx)
        .await?
        .rows_affected();
    Ok(dropped < BATCH as u64)
}
