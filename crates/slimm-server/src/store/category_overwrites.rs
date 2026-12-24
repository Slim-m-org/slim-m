// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Category permissions (decision 0064): a category's own overwrites, and the
//! copy a synced channel carries of them. The evaluator never reads these
//! rows; a sync only changes which `channel_overwrites` rows a channel holds.

use anyhow::Context;
use uuid::Uuid;

use super::Store;
use super::overwrites_batch::OverwriteBatchEntry;
use super::permissions::{ChannelOverwrite, OverwritePair};
use super::pool_access::Turn;
use super::sub_category_overwrites::{copy_into_synced_sub_categories, synced_channels_beneath};
use super::voice_rooms::copy_lobby_overwrites_into_rooms;
use crate::ids::{ChannelCategoryId, ChannelId};
use crate::permissions::Permissions;

/// Replaces `channel`'s overwrites with `category`'s, and its rooms' with them, and marks it synced.
pub(super) async fn copy_category_overwrites(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    channel: ChannelId,
    category: ChannelCategoryId,
) -> Result<(), sqlx::Error> {
    sqlx::query!(
        "DELETE FROM channel_overwrites WHERE channel_id = ?",
        channel
    )
    .execute(&mut **tx)
    .await?;
    sqlx::query!(
        "INSERT INTO channel_overwrites (channel_id, target_type, target_id, allow, deny)
         SELECT ?, target_type, target_id, allow, deny
         FROM category_overwrites WHERE category_id = ?",
        channel,
        category
    )
    .execute(&mut **tx)
    .await?;
    sqlx::query!(
        "UPDATE channels SET permissions_synced = 1 WHERE id = ?",
        channel
    )
    .execute(&mut **tx)
    .await?;
    copy_lobby_overwrites_into_rooms(tx, channel).await
}

/// Marks `channel` as holding its own overwrites, after an edit of its own.
pub(super) async fn mark_unsynced<'e, E>(executor: E, channel: ChannelId) -> anyhow::Result<()>
where
    E: sqlx::SqliteExecutor<'e>,
{
    sqlx::query!(
        "UPDATE channels SET permissions_synced = 0 WHERE id = ?",
        channel
    )
    .execute(executor)
    .await
    .context("mark channel unsynced")?;
    Ok(())
}

/// Sets each row on a category; an empty one removes that target.
pub(super) async fn write_category_rows(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    category: ChannelCategoryId,
    entries: &[OverwriteBatchEntry],
) -> Result<(), sqlx::Error> {
    for entry in entries {
        if entry.allow == Permissions::NONE && entry.deny == Permissions::NONE {
            sqlx::query!(
                "DELETE FROM category_overwrites
                     WHERE category_id = ? AND target_type = ? AND target_id = ?",
                category,
                entry.target_type,
                entry.target_id
            )
            .execute(&mut **tx)
            .await?;
            continue;
        }
        let (allow, deny) = (entry.allow.bits(), entry.deny.bits());
        sqlx::query!(
            "INSERT INTO category_overwrites (category_id, target_type, target_id, allow, deny)
                 VALUES (?, ?, ?, ?, ?)
                 ON CONFLICT(category_id, target_type, target_id)
                 DO UPDATE SET allow = excluded.allow, deny = excluded.deny",
            category,
            entry.target_type,
            entry.target_id,
            allow,
            deny
        )
        .execute(&mut **tx)
        .await?;
    }
    Ok(())
}

type Row = (String, Uuid, i64, i64);

fn overwrites_of(rows: Vec<Row>) -> Vec<ChannelOverwrite> {
    rows.into_iter()
        .map(|(target_type, target_id, allow, deny)| ChannelOverwrite {
            target_type,
            target_id,
            allow: Permissions::from_bits(allow),
            deny: Permissions::from_bits(deny),
        })
        .collect()
}

pub(super) async fn category_rows(
    conn: &mut sqlx::SqliteConnection,
    category: ChannelCategoryId,
) -> Result<Vec<ChannelOverwrite>, sqlx::Error> {
    let rows = sqlx::query_as(
        "SELECT target_type, target_id, allow, deny FROM category_overwrites WHERE category_id = ?",
    )
    .bind(category)
    .fetch_all(conn)
    .await?;
    Ok(overwrites_of(rows))
}

async fn channel_rows(
    conn: &mut sqlx::SqliteConnection,
    channel: ChannelId,
) -> Result<Vec<ChannelOverwrite>, sqlx::Error> {
    let rows = sqlx::query_as(
        "SELECT target_type, target_id, allow, deny FROM channel_overwrites WHERE channel_id = ?",
    )
    .bind(channel)
    .fetch_all(conn)
    .await?;
    Ok(overwrites_of(rows))
}

impl Store {
    pub async fn category_overwrites(
        &self,
        category: ChannelCategoryId,
    ) -> anyhow::Result<Vec<ChannelOverwrite>> {
        let rows = sqlx::query!(
            r#"SELECT target_type AS "target_type!",
                      target_id AS "target_id!: Uuid",
                      allow AS "allow!: Permissions",
                      deny AS "deny!: Permissions"
               FROM category_overwrites
               WHERE category_id = ?
               ORDER BY target_type, target_id"#,
            category
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|r| ChannelOverwrite {
                target_type: r.target_type,
                target_id: r.target_id,
                allow: r.allow,
                deny: r.deny,
            })
            .collect())
    }

    /// One category overwrite's current pair, for the escalation check.
    pub async fn category_overwrite_for(
        &self,
        category: ChannelCategoryId,
        target_type: &str,
        target_id: Uuid,
    ) -> anyhow::Result<Option<(Permissions, Permissions)>> {
        let row = sqlx::query!(
            r#"SELECT allow AS "allow!: Permissions", deny AS "deny!: Permissions"
               FROM category_overwrites
               WHERE category_id = ? AND target_type = ? AND target_id = ?"#,
            category,
            target_type,
            target_id
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|r| (r.allow, r.deny)))
    }

    /// Applies `entries` (an all-zero pair removes that target) and copies the result
    /// down through everything synced beneath it; a sub-category's own save un-syncs it.
    pub async fn set_category_overwrites(
        &self,
        Turn { mut tx, .. }: Turn,
        category: ChannelCategoryId,
        entries: &[OverwriteBatchEntry],
    ) -> anyhow::Result<Vec<OverwritePair>> {
        let held = category_rows(&mut tx, category).await?;
        let was = entries
            .iter()
            .map(|e| {
                held.iter()
                    .find(|o| o.target_type == e.target_type && o.target_id == e.target_id)
                    .map_or((Permissions::NONE, Permissions::NONE), |o| {
                        (o.allow, o.deny)
                    })
            })
            .collect();
        let nested = sqlx::query_scalar!(
            r#"SELECT parent_id IS NOT NULL AS "nested!: bool"
               FROM channel_categories WHERE id = ?"#,
            category
        )
        .fetch_optional(&mut *tx)
        .await?
        .unwrap_or(false);
        if nested {
            sqlx::query!(
                "UPDATE channel_categories SET permissions_synced = 0 WHERE id = ?",
                category
            )
            .execute(&mut *tx)
            .await?;
        }
        write_category_rows(&mut tx, category, entries).await?;
        if !nested {
            copy_into_synced_sub_categories(&mut tx, category).await?;
        }
        for (channel, home) in synced_channels_beneath(&mut *tx, category).await? {
            copy_category_overwrites(&mut tx, channel, home).await?;
        }
        tx.commit().await?;
        Ok(was)
    }

    /// Whether `channel` follows its category; None for a missing channel.
    pub async fn channel_permissions_synced(
        &self,
        channel: ChannelId,
    ) -> anyhow::Result<Option<bool>> {
        Ok(sqlx::query_scalar!(
            r#"SELECT permissions_synced AS "synced!: bool" FROM channels WHERE id = ?"#,
            channel
        )
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Syncs `channel` to its category, returning its rows before and after; None when it has none.
    pub async fn sync_channel_permissions(
        &self,
        Turn { mut tx, .. }: Turn,
        channel: ChannelId,
    ) -> anyhow::Result<Option<(Vec<ChannelOverwrite>, Vec<ChannelOverwrite>)>> {
        let category = sqlx::query_scalar!(
            r#"SELECT category_id AS "category_id: ChannelCategoryId"
               FROM channels WHERE id = ? AND deleted_at IS NULL"#,
            channel
        )
        .fetch_optional(&mut *tx)
        .await?
        .flatten();
        let Some(category) = category else {
            return Ok(None);
        };
        let before = channel_rows(&mut tx, channel).await?;
        copy_category_overwrites(&mut tx, channel, category).await?;
        let after = channel_rows(&mut tx, channel).await?;
        tx.commit().await?;
        Ok(Some((before, after)))
    }
}
