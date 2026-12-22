// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The exceptions to the id rule, and the range lookup that turns a snowflake back into a row.

use std::collections::HashMap;
use std::sync::{Arc, PoisonError, RwLock};

use slimm_discord::ids::{Kind, Snowflake};
use tokio::sync::OnceCell;
use uuid::Uuid;

use crate::store::Store;

/// Every override, mirrored in memory: ids are translated on every event and overrides are few.
#[derive(Default)]
pub(in crate::store) struct Overrides {
    loaded: OnceCell<()>,
    both: RwLock<Maps>,
}

#[derive(Default)]
struct Maps {
    by_id: HashMap<(Kind, Uuid), Snowflake>,
    by_snowflake: HashMap<(Kind, Snowflake), Uuid>,
}

impl Maps {
    fn insert(&mut self, kind: Kind, snowflake: Snowflake, id: Uuid) {
        if let Some(old) = self.by_id.insert((kind, id), snowflake) {
            self.by_snowflake.remove(&(kind, old));
        }
        if let Some(old) = self.by_snowflake.insert((kind, snowflake), id)
            && old != id
        {
            self.by_id.remove(&(kind, old));
        }
    }
}

const KINDS: [Kind; 11] = [
    Kind::Guild,
    Kind::Channel,
    Kind::Message,
    Kind::User,
    Kind::Role,
    Kind::Emoji,
    Kind::Attachment,
    Kind::Webhook,
    Kind::Command,
    Kind::Interaction,
    Kind::Sticker,
];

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
        Kind::Interaction => "SELECT id FROM interactions WHERE id BETWEEN ? AND ? ORDER BY id",
        Kind::Guild | Kind::Attachment | Kind::Sticker => return None,
    })
}

impl Store {
    async fn loaded_overrides(&self) -> anyhow::Result<&Arc<Overrides>> {
        let overrides = &self.discord_overrides;
        overrides
            .loaded
            .get_or_try_init(|| async {
                let rows: Vec<(i64, i64, Uuid)> =
                    sqlx::query_as("SELECT kind, snowflake, id FROM discord_id_overrides")
                        .fetch_all(&self.pool)
                        .await?;
                let mut both = overrides
                    .both
                    .write()
                    .unwrap_or_else(PoisonError::into_inner);
                for (kind, snowflake, id) in rows {
                    let Some(kind) = KINDS.into_iter().find(|k| *k as i64 == kind) else {
                        continue;
                    };
                    both.insert(kind, Snowflake(snowflake.cast_unsigned()), id);
                }
                anyhow::Ok(())
            })
            .await?;
        Ok(overrides)
    }

    /// The snowflake `id` is stored under, when it is an exception to the rule.
    pub async fn discord_override_of(
        &self,
        kind: Kind,
        id: Uuid,
    ) -> anyhow::Result<Option<Snowflake>> {
        let overrides = self.loaded_overrides().await?;
        let both = overrides
            .both
            .read()
            .unwrap_or_else(PoisonError::into_inner);
        Ok(both.by_id.get(&(kind, id)).copied())
    }

    /// The row an exceptional snowflake names.
    pub async fn discord_override_at(
        &self,
        kind: Kind,
        snowflake: Snowflake,
    ) -> anyhow::Result<Option<Uuid>> {
        let overrides = self.loaded_overrides().await?;
        let both = overrides
            .both
            .read()
            .unwrap_or_else(PoisonError::into_inner);
        Ok(both.by_snowflake.get(&(kind, snowflake)).copied())
    }

    /// Gives `id` this snowflake for good. False when the number already names another object.
    /// The one writer of the table, so the mirror in memory can never fall behind.
    pub async fn set_discord_override(
        &self,
        kind: Kind,
        snowflake: Snowflake,
        id: Uuid,
    ) -> anyhow::Result<bool> {
        let overrides = self.loaded_overrides().await?;
        let mut tx = self.begin_write().await?;
        let holder: Option<Uuid> = sqlx::query_scalar(
            "SELECT id FROM discord_id_overrides WHERE kind = ? AND snowflake = ?",
        )
        .bind(kind as i64)
        .bind(snowflake.0.cast_signed())
        .fetch_optional(&mut *tx)
        .await?;
        if holder.is_some_and(|holder| holder != id) {
            return Ok(false);
        }
        sqlx::query("DELETE FROM discord_id_overrides WHERE kind = ? AND id = ?")
            .bind(kind as i64)
            .bind(id)
            .execute(&mut *tx)
            .await?;
        sqlx::query("INSERT INTO discord_id_overrides (kind, snowflake, id) VALUES (?, ?, ?)")
            .bind(kind as i64)
            .bind(snowflake.0.cast_signed())
            .bind(id)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        let mut both = overrides
            .both
            .write()
            .unwrap_or_else(PoisonError::into_inner);
        both.insert(kind, snowflake, id);
        Ok(true)
    }

    /// The rows of `kind` whose own number is `snowflake` by the rule, oldest id first.
    pub async fn discord_rows_at(
        &self,
        kind: Kind,
        snowflake: Snowflake,
    ) -> anyhow::Result<Vec<Uuid>> {
        let Some(sql) = range_sql(kind) else {
            return Ok(Vec::new());
        };
        let (low, high) = snowflake.uuid_range();
        let near: Vec<Uuid> = sqlx::query_scalar(sql)
            .bind(low)
            .bind(high)
            .fetch_all(&self.pool)
            .await?;
        let same = |id: &Uuid| Snowflake::from_uuid(*id) == Some(snowflake);
        Ok(near.into_iter().filter(same).collect())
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
        Ok(
            sqlx::query_scalar("SELECT id FROM roles WHERE is_everyone = 1")
                .fetch_optional(&self.pool)
                .await?,
        )
    }
}
