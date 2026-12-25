// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a module's web app remembers for one member (decision 0149): one opaque JSON value each.

use super::super::{Store, now_ms};
use crate::ids::UserId;

/// Longest value kept for one member and module, as JSON text.
pub const MAX_WEB_APP_SAVE_BYTES: usize = 2048;

impl Store {
    /// What `module_id`'s page last saved for `user`, as JSON text.
    pub async fn web_app_save(
        &self,
        module_id: &str,
        user: UserId,
    ) -> anyhow::Result<Option<String>> {
        Ok(sqlx::query_scalar!(
            r#"SELECT value AS "value!" FROM web_app_saves WHERE module_id = ? AND user_id = ?"#,
            module_id,
            user
        )
        .fetch_optional(&self.pool)
        .await?)
    }

    /// Replaces the saved value, or with `None` forgets it. False when the account is closed, so a
    /// page still open cannot write back what the deletion just purged.
    pub async fn set_web_app_save(
        &self,
        module_id: &str,
        user: UserId,
        value: Option<&str>,
    ) -> anyhow::Result<bool> {
        let Some(value) = value else {
            sqlx::query!(
                "DELETE FROM web_app_saves WHERE module_id = ? AND user_id = ?",
                module_id,
                user
            )
            .execute(&self.writer)
            .await?;
            return Ok(true);
        };
        let now = now_ms();
        let written = sqlx::query!(
            "INSERT INTO web_app_saves (module_id, user_id, value, updated_at)
             SELECT m.id, u.id, ?, ? FROM installed_modules m, users u
             WHERE m.id = ? AND u.id = ? AND u.deleted_at IS NULL
             ON CONFLICT(module_id, user_id) DO UPDATE SET
                 value = excluded.value, updated_at = excluded.updated_at",
            value,
            now,
            module_id,
            user
        )
        .execute(&self.writer)
        .await?;
        Ok(written.rows_affected() == 1)
    }
}
