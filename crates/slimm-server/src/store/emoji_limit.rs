// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The admin's limit on the Space's own custom emoji. Bots' application emoji do not count.
//!
//! It refuses additions only, so nothing here ever deletes or hides an emoji.

use anyhow::Context;
use sqlx::SqliteConnection;

use super::{Store, now_ms};

/// How many more of the Space's emoji fit, `None` without a limit.
///
/// Ask inside the write transaction that adds them, or two adds can both take the last place.
pub(super) async fn room_left(conn: &mut SqliteConnection) -> Result<Option<i64>, sqlx::Error> {
    let room = sqlx::query_scalar!(
        r#"SELECT MAX(custom_emoji_limit
                  - (SELECT COUNT(*) FROM custom_emoji WHERE bot_id IS NULL), 0) AS "room!: i64"
           FROM space_settings WHERE id = 1 AND custom_emoji_limit > 0"#
    )
    .fetch_optional(conn)
    .await?;
    Ok(room)
}

impl Store {
    /// The limit in force, 0 for none.
    pub async fn custom_emoji_limit(&self) -> anyhow::Result<i64> {
        sqlx::query_scalar!(
            r#"SELECT custom_emoji_limit AS "l!: i64" FROM space_settings WHERE id = 1"#
        )
        .fetch_one(&self.pool)
        .await
        .context("read custom emoji limit")
    }

    /// Sets the limit, 0 for none, and returns the one it replaces.
    pub async fn set_custom_emoji_limit(&self, limit: i64) -> anyhow::Result<i64> {
        let mut tx = self.begin_write().await?;
        let previous = sqlx::query_scalar!(
            r#"SELECT custom_emoji_limit AS "l!: i64" FROM space_settings WHERE id = 1"#
        )
        .fetch_one(&mut *tx)
        .await?;
        let now = now_ms();
        sqlx::query!(
            "UPDATE space_settings SET custom_emoji_limit = ?, updated_at = ? WHERE id = 1",
            limit,
            now
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(previous)
    }

    /// How many more emoji fit right now, `None` without a limit. Advisory outside a write.
    pub async fn custom_emoji_room(&self) -> anyhow::Result<Option<i64>> {
        Ok(room_left(&mut *self.pool.acquire().await?).await?)
    }
}
