// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The key-value store behind a module's web app (decision 0149). Values are opaque JSON text and
//! every row belongs to the member whose page wrote it.

use super::super::{Store, now_ms};
use crate::ids::UserId;

/// Longest value under one key, as JSON text.
pub const MAX_WEB_APP_VALUE_BYTES: usize = 2048;
/// Keys one member may hold in one module, private and shared together.
pub const MAX_WEB_APP_KEYS: i64 = 64;
/// Keys plus values one member may hold in one module, in bytes.
pub const MAX_WEB_APP_BYTES: i64 = 64 * 1024;

/// Which of a member's own entries a call means.
#[derive(Debug, Clone, Copy)]
pub struct WebAppSlot<'a> {
    pub module_id: &'a str,
    pub user: UserId,
    pub shared: bool,
    pub key: &'a str,
}

/// A value and the version its next write may name.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WebAppValue {
    pub value: String,
    pub version: i64,
}

/// How a write ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum WebAppWrite {
    /// The version the entry now has; 0 once it is deleted.
    Done(i64),
    /// The entry was not at the expected version, and this is what it holds.
    Changed(Option<WebAppValue>),
    /// The write would pass the member's key or byte limit.
    Full,
    /// The account or the module is gone.
    Gone,
}

/// One member's shared entry, as everyone who can open the app may read it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SharedEntry {
    pub id: i64,
    pub user: UserId,
    pub key: String,
    pub value: String,
    pub version: i64,
}

/// Where a list of shared entries starts and stops: keys from `from` up to but not including `until`,
/// after the entry `after` names.
#[derive(Debug, Clone, Copy)]
pub struct SharedRange<'a> {
    pub from: &'a str,
    pub until: &'a str,
    pub after: Option<(&'a str, i64)>,
    pub limit: i64,
}

impl Store {
    pub async fn web_app_value(&self, slot: WebAppSlot<'_>) -> anyhow::Result<Option<WebAppValue>> {
        Ok(sqlx::query_as!(
            WebAppValue,
            "SELECT value, version FROM web_app_store
             WHERE module_id = ? AND user_id = ? AND shared = ? AND key = ?",
            slot.module_id,
            slot.user,
            slot.shared,
            slot.key
        )
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Writes `value`, or with `None` deletes the entry. With `expect`, only when the entry is at
    /// that version (0 for absent). The check, the limits and the write share one transaction, so
    /// of two windows writing at once exactly one wins.
    pub async fn write_web_app_value(
        &self,
        slot: WebAppSlot<'_>,
        value: Option<&str>,
        expect: Option<i64>,
    ) -> anyhow::Result<WebAppWrite> {
        let mut tx = self.begin_write().await?;
        let current = sqlx::query_as!(
            WebAppValue,
            "SELECT value, version FROM web_app_store
             WHERE module_id = ? AND user_id = ? AND shared = ? AND key = ?",
            slot.module_id,
            slot.user,
            slot.shared,
            slot.key
        )
        .fetch_optional(&mut *tx)
        .await?;
        let had = current.as_ref().map_or(0, |c| c.version);
        if expect.is_some_and(|wanted| wanted != had) {
            return Ok(WebAppWrite::Changed(current));
        }
        let Some(value) = value else {
            sqlx::query!(
                "DELETE FROM web_app_store
                 WHERE module_id = ? AND user_id = ? AND shared = ? AND key = ?",
                slot.module_id,
                slot.user,
                slot.shared,
                slot.key
            )
            .execute(&mut *tx)
            .await?;
            tx.commit().await?;
            return Ok(WebAppWrite::Done(0));
        };
        let held = sqlx::query!(
            r#"SELECT COUNT(*) AS "keys!: i64",
                      COALESCE(SUM(length(CAST(key AS BLOB)) + length(CAST(value AS BLOB))), 0) AS "bytes!: i64"
               FROM web_app_store
               WHERE module_id = ? AND user_id = ? AND NOT (shared = ? AND key = ?)"#,
            slot.module_id,
            slot.user,
            slot.shared,
            slot.key
        )
        .fetch_one(&mut *tx)
        .await?;
        let adds = i64::try_from(slot.key.len() + value.len())?;
        if held.keys + 1 > MAX_WEB_APP_KEYS || held.bytes + adds > MAX_WEB_APP_BYTES {
            return Ok(WebAppWrite::Full);
        }
        let now = now_ms();
        // From the clock, so a key deleted and written again never repeats a version a window still holds.
        let version = now.max(had + 1);
        let written = sqlx::query!(
            "INSERT INTO web_app_store (module_id, user_id, shared, key, value, version, updated_at)
             SELECT m.id, u.id, ?, ?, ?, ?, ? FROM installed_modules m, users u
             WHERE m.id = ? AND u.id = ? AND u.deleted_at IS NULL
             ON CONFLICT(module_id, user_id, shared, key) DO UPDATE SET
                 value = excluded.value, version = excluded.version,
                 updated_at = excluded.updated_at",
            slot.shared,
            slot.key,
            value,
            version,
            now,
            slot.module_id,
            slot.user
        )
        .execute(&mut *tx)
        .await?;
        if written.rows_affected() != 1 {
            return Ok(WebAppWrite::Gone);
        }
        tx.commit().await?;
        Ok(WebAppWrite::Done(version))
    }

    /// The keys `user` holds in one half of the store, in order.
    pub async fn web_app_keys(
        &self,
        module_id: &str,
        user: UserId,
        shared: bool,
    ) -> anyhow::Result<Vec<String>> {
        Ok(sqlx::query_scalar!(
            "SELECT key FROM web_app_store
             WHERE module_id = ? AND user_id = ? AND shared = ? ORDER BY key",
            module_id,
            user,
            shared
        )
        .fetch_all(&self.pool)
        .await?)
    }

    /// Everyone's shared entries in `range`, by key and then oldest entry first; members removed
    /// from the Space are left out.
    pub async fn shared_web_app_entries(
        &self,
        module_id: &str,
        range: SharedRange<'_>,
    ) -> anyhow::Result<Vec<SharedEntry>> {
        let (after_key, after_id) = range.after.unwrap_or(("", 0));
        Ok(sqlx::query_as!(
            SharedEntry,
            r#"SELECT s.id AS "id!", s.user_id AS "user!: UserId", s.key AS "key!",
                      s.value AS "value!", s.version AS "version!"
               FROM web_app_store s
               WHERE s.module_id = ? AND s.shared = 1 AND s.key >= ? AND s.key < ?
                 AND (s.key, s.id) > (?, ?)
                 AND NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = s.user_id)
               ORDER BY s.key, s.id LIMIT ?"#,
            module_id,
            range.from,
            range.until,
            after_key,
            after_id,
            range.limit
        )
        .fetch_all(&self.pool)
        .await?)
    }
}
