// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The pictures single posts through webhooks were shown with on Discord, each kept here once.

use uuid::Uuid;

use crate::store::{Store, now_ms};

/// Posts given their picture in one step, so that others can write in between.
const NAMED_AT_ONCE: i64 = 500;

impl Store {
    /// Addresses that begin with `prefix` and that posts name, the most used first.
    pub(crate) async fn post_pictures_elsewhere(
        &self,
        prefix: &str,
    ) -> anyhow::Result<Vec<String>> {
        Ok(sqlx::query_scalar(
            "SELECT url FROM webhook_message_pictures WHERE url >= ?1 AND url < ?1 || char(0x10FFFF)
              GROUP BY url ORDER BY COUNT(*) DESC, url",
        )
        .bind(prefix)
        .fetch_all(&self.pool)
        .await?)
    }

    /// The name of the picture an address stands for, when it is here.
    pub(crate) async fn kept_post_picture(&self, address: &str) -> anyhow::Result<Option<String>> {
        let name = sqlx::query_scalar("SELECT name FROM discord_post_pictures WHERE address = ?");
        Ok(name.bind(address).fetch_optional(&self.pool).await?)
    }

    pub(crate) async fn count_post_pictures(&self) -> anyhow::Result<i64> {
        let count = sqlx::query_scalar("SELECT COUNT(*) FROM discord_post_pictures");
        Ok(count.fetch_one(&self.pool).await?)
    }

    pub(crate) async fn keep_post_picture(
        &self,
        id: Uuid,
        address: &str,
        name: &str,
    ) -> anyhow::Result<()> {
        sqlx::query(
            "INSERT INTO discord_post_pictures (id, address, name, stored_at) VALUES (?, ?, ?, ?)",
        )
        .bind(id)
        .bind(address)
        .bind(name)
        .bind(now_ms())
        .execute(&self.writer)
        .await?;
        Ok(())
    }

    /// Has every post that names `address` name the picture here instead.
    pub(crate) async fn name_post_picture(&self, address: &str, name: &str) -> anyhow::Result<()> {
        loop {
            let named = sqlx::query(
                "UPDATE webhook_message_pictures SET url = ? WHERE message_id IN
                   (SELECT message_id FROM webhook_message_pictures WHERE url = ? LIMIT ?)",
            )
            .bind(name)
            .bind(address)
            .bind(NAMED_AT_ONCE)
            .execute(&self.writer)
            .await?;
            if named.rows_affected() < NAMED_AT_ONCE as u64 {
                return Ok(());
            }
        }
    }

    /// Forgets the pictures no post names any more, and returns them.
    pub(crate) async fn forget_unused_post_pictures(&self) -> anyhow::Result<Vec<Uuid>> {
        Ok(sqlx::query_scalar(
            "DELETE FROM discord_post_pictures
              WHERE NOT EXISTS (SELECT 1 FROM webhook_message_pictures w
                                 WHERE w.url = discord_post_pictures.name) RETURNING id",
        )
        .fetch_all(&self.writer)
        .await?)
    }

    pub(crate) async fn is_post_picture(&self, id: Uuid) -> anyhow::Result<bool> {
        let known =
            sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM discord_post_pictures WHERE id = ?)");
        Ok(known.bind(id).fetch_one(&self.pool).await?)
    }
}
