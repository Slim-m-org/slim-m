// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What only a sync with the bot of the host has to keep.

use uuid::Uuid;

use crate::store::Store;

impl Store {
    /// Which bot it is, known once the gate lets this Space in.
    pub(crate) async fn name_discord_link_bot(
        &self,
        id: Uuid,
        (bot, name): (i64, &str),
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_links SET bot_id = ?1, bot_name = ?2 WHERE id = ?3 AND (bot_id, bot_name) IS NOT (?1, ?2)")
            .bind(bot)
            .bind(name)
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Whether the bot may use webhooks on that server. True when that is news.
    pub(crate) async fn set_discord_link_may_write(
        &self,
        id: Uuid,
        may_write: bool,
    ) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE discord_links SET may_write = ?1 WHERE id = ?2 AND may_write != ?1",
        )
        .bind(may_write)
        .bind(id)
        .execute(&self.writer)
        .await?;
        Ok(done.rows_affected() == 1)
    }

    pub(crate) async fn owes_host_the_end(&self, id: Uuid, owes: bool) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_links SET owes_end = ? WHERE id = ?")
            .bind(owes)
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }
}
