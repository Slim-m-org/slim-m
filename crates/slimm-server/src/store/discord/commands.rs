// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Commands registered through the Discord-compatible API.

use std::collections::HashSet;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};

use uuid::Uuid;

use crate::ids::UserId;
use crate::store::{Store, now_ms};

/// One registered command. `body` is the JSON the bot sent, already checked.
#[derive(Debug, Clone, sqlx::FromRow)]
pub struct StoredCommand {
    pub id: Uuid,
    pub bot_id: UserId,
    pub in_guild: bool,
    pub kind: i64,
    pub name: String,
    pub body: String,
    /// Changes with every edit; a UUIDv7, so its snowflake grows.
    pub version: Uuid,
    /// Since when the command has its name.
    pub created_at: i64,
}

/// What a bot registers: the kind, the name and the body as JSON.
#[derive(Debug, Clone)]
pub struct NewCommand {
    pub kind: i64,
    pub name: String,
    pub body: String,
}

/// Every registered command, read once until one of them changes.
#[derive(Default)]
pub(in crate::store) struct CommandList {
    changes: AtomicU64,
    /// The list as read after that many changes.
    read: Mutex<Option<(u64, Arc<Vec<StoredCommand>>)>>,
}

impl CommandList {
    /// To be called once a change is committed.
    fn changed(&self) {
        self.changes.fetch_add(1, Ordering::Release);
    }

    fn at(&self, changes: u64) -> Option<Arc<Vec<StoredCommand>>> {
        let read = self.read.lock().unwrap_or_else(PoisonError::into_inner);
        let (when, list) = read.as_ref()?;
        (*when == changes).then(|| list.clone())
    }

    fn keep(&self, changes: u64, list: &Arc<Vec<StoredCommand>>) {
        let mut read = self.read.lock().unwrap_or_else(PoisonError::into_inner);
        *read = Some((changes, list.clone()));
    }
}

const COLUMNS: &str = "id, bot_id, in_guild, kind, name, body, version, created_at";

impl Store {
    pub async fn discord_commands_of(
        &self,
        bot_id: UserId,
        in_guild: bool,
    ) -> anyhow::Result<Vec<StoredCommand>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM discord_commands WHERE bot_id = ? AND in_guild = ? ORDER BY id"
        );
        Ok(sqlx::query_as(sqlx::AssertSqlSafe(sql))
            .bind(bot_id)
            .bind(in_guild)
            .fetch_all(&self.pool)
            .await?)
    }

    pub async fn discord_command(&self, id: Uuid) -> anyhow::Result<Option<StoredCommand>> {
        let sql = format!("SELECT {COLUMNS} FROM discord_commands WHERE id = ?");
        Ok(sqlx::query_as(sqlx::AssertSqlSafe(sql))
            .bind(id)
            .fetch_optional(&self.pool)
            .await?)
    }

    /// Every command anybody registered, the server's own before the global ones.
    pub(crate) async fn all_discord_commands(&self) -> anyhow::Result<Arc<Vec<StoredCommand>>> {
        // Counted before the list is read: a change in between makes the next caller read again.
        let changes = self.discord_commands.changes.load(Ordering::Acquire);
        if let Some(known) = self.discord_commands.at(changes) {
            return Ok(known);
        }
        let sql = format!("SELECT {COLUMNS} FROM discord_commands ORDER BY in_guild DESC, id");
        let list = sqlx::query_as(sqlx::AssertSqlSafe(sql));
        let list = Arc::new(list.fetch_all(&self.pool).await?);
        self.discord_commands.keep(changes, &list);
        Ok(list)
    }

    /// The bots among them whose token still works.
    pub(crate) async fn bots_with_discord_commands(&self) -> anyhow::Result<HashSet<UserId>> {
        let bots: Vec<UserId> = sqlx::query_scalar(
            "SELECT DISTINCT t.bot_user_id FROM bot_tokens t JOIN users u ON u.id = t.bot_user_id
             WHERE t.revoked_at IS NULL AND u.deleted_at IS NULL
               AND EXISTS (SELECT 1 FROM discord_commands c WHERE c.bot_id = t.bot_user_id)",
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(bots.into_iter().collect())
    }

    /// Creates the command, or replaces the one of the same kind and name, keeping its id.
    /// True when it is new.
    pub async fn put_discord_command(
        &self,
        bot_id: UserId,
        in_guild: bool,
        new: &NewCommand,
    ) -> anyhow::Result<(StoredCommand, bool)> {
        let mut tx = self.begin_write().await?;
        let (stored, fresh) = put(&mut tx, bot_id, in_guild, new).await?;
        tx.commit().await?;
        self.discord_commands.changed();
        Ok((stored, fresh))
    }

    /// Makes `wanted` the bot's whole list in this scope. A command that stays keeps its id.
    pub async fn replace_discord_commands(
        &self,
        bot_id: UserId,
        in_guild: bool,
        wanted: &[NewCommand],
    ) -> anyhow::Result<Vec<StoredCommand>> {
        let mut tx = self.begin_write().await?;
        let mut stored = Vec::with_capacity(wanted.len());
        for new in wanted {
            stored.push(put(&mut tx, bot_id, in_guild, new).await?.0);
        }
        let mut gone = sqlx::QueryBuilder::new("DELETE FROM discord_commands WHERE bot_id = ");
        gone.push_bind(bot_id)
            .push(" AND in_guild = ")
            .push_bind(in_guild);
        if !stored.is_empty() {
            gone.push(" AND id NOT IN (");
            let mut list = gone.separated(", ");
            for command in &stored {
                list.push_bind(command.id);
            }
            gone.push(")");
        }
        gone.build().execute(&mut *tx).await?;
        tx.commit().await?;
        self.discord_commands.changed();
        Ok(stored)
    }

    /// Changes a command in place. False when another one already has the new name.
    pub async fn edit_discord_command(&self, id: Uuid, new: &NewCommand) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE OR IGNORE discord_commands
             SET created_at = CASE WHEN kind = ?1 AND name = ?2 THEN created_at ELSE ?6 END,
                 kind = ?1, name = ?2, body = ?3, version = ?4 WHERE id = ?5",
        )
        .bind(new.kind)
        .bind(&new.name)
        .bind(&new.body)
        .bind(Uuid::now_v7())
        .bind(id)
        .bind(now_ms())
        .execute(&self.writer)
        .await?;
        self.discord_commands.changed();
        Ok(done.rows_affected() == 1)
    }

    pub async fn delete_discord_command(&self, id: Uuid) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_commands WHERE id = ?")
            .bind(id)
            .execute(&self.writer)
            .await?;
        self.discord_commands.changed();
        Ok(())
    }
}

async fn put(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    bot_id: UserId,
    in_guild: bool,
    new: &NewCommand,
) -> anyhow::Result<(StoredCommand, bool)> {
    let fresh_id = Uuid::now_v7();
    let sql = format!(
        "INSERT INTO discord_commands (id, bot_id, in_guild, kind, name, body, version, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?)
         ON CONFLICT(bot_id, in_guild, kind, name) DO UPDATE
             SET version = CASE WHEN body = excluded.body THEN version ELSE excluded.version END,
                 body = excluded.body
         RETURNING {COLUMNS}"
    );
    let stored: StoredCommand = sqlx::query_as(sqlx::AssertSqlSafe(sql))
        .bind(fresh_id)
        .bind(bot_id)
        .bind(in_guild)
        .bind(new.kind)
        .bind(&new.name)
        .bind(&new.body)
        .bind(Uuid::now_v7())
        .bind(now_ms())
        .fetch_one(&mut **tx)
        .await?;
    let fresh = stored.id == fresh_id;
    Ok((stored, fresh))
}
