// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What is left of a copied server once its channels are taken out: categories, roles, people
//! and the tables of the copy. Another server can be here as well, and nothing of it goes.

use std::collections::HashSet;

use slimm_discord::ids::Kind;
use uuid::Uuid;

use super::removal::delete_by_id;
use crate::ids::{ChannelCategoryId, RoleId, UserId};
use crate::store::{Store, now_ms};

impl Store {
    /// Categories copied from a server that hold no channel any more.
    pub(crate) async fn empty_copied_categories(
        &self,
        guild: i64,
    ) -> anyhow::Result<Vec<ChannelCategoryId>> {
        let made = self.made_here("category_here", guild).await?;
        let ids: Vec<ChannelCategoryId> = sqlx::query_scalar(
            "SELECT id FROM channel_categories g WHERE NOT EXISTS
                (SELECT 1 FROM channels c WHERE c.category_id = g.id AND c.deleted_at IS NULL)",
        )
        .fetch_all(&self.pool)
        .await?;
        let ids = ids.into_iter();
        Ok(ids.filter(|id| made.contains(&id.0)).collect())
    }

    /// What was made here for the objects of one server; another one can be here as well.
    async fn made_here(&self, kind: &str, guild: i64) -> anyhow::Result<HashSet<Uuid>> {
        let ids: Vec<String> = sqlx::query_scalar(
            "SELECT json_extract(raw, '$.id') FROM discord_objects WHERE kind = ? AND guild_id = ?",
        )
        .bind(kind)
        .bind(guild)
        .fetch_all(&self.pool)
        .await?;
        let ids = ids.iter().map(|id| Uuid::parse_str(id));
        Ok(ids.collect::<Result<_, _>>()?)
    }

    pub(crate) async fn forget_copied_category(&self, id: ChannelCategoryId) -> anyhow::Result<()> {
        self.delete_category(id).await?;
        let mut tx = self.begin_write().await?;
        for sql in [
            "UPDATE channels SET category_id = NULL WHERE category_id = ?",
            "DELETE FROM discord_id_overrides WHERE kind = 2 AND id = ?",
            "DELETE FROM channel_categories WHERE id = ?",
        ] {
            sqlx::query(sql).bind(id).execute(&mut *tx).await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Roles copied from a server, and whether a member has each.
    pub(crate) async fn copied_roles(
        &self,
        guild: i64,
    ) -> anyhow::Result<Vec<(RoleId, String, bool)>> {
        let made = self.made_here("role_here", guild).await?;
        let rows: Vec<(RoleId, String, bool)> = sqlx::query_as(
            "SELECT r.id, r.name, EXISTS (SELECT 1 FROM member_roles m JOIN users u ON u.id = m.user_id
                                           WHERE m.role_id = r.id AND u.is_webhook = 0 AND u.deleted_at IS NULL)
               FROM roles r WHERE r.is_everyone = 0 AND r.is_bots_role = 0 ORDER BY r.position DESC",
        )
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows.filter(|(id, ..)| made.contains(&id.0)).collect())
    }

    pub(crate) async fn forget_discord_number(&self, kind: Kind, id: Uuid) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM discord_id_overrides WHERE kind = ? AND id = ?")
            .bind(kind as i64)
            .bind(id)
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    /// Copied people without a message that is still here and who are from no other server, some
    /// at a time, those after `after`. Whom the Space put out stays, or the next copy forgets it.
    pub(crate) async fn unneeded_copied_people(
        &self,
        guild: i64,
        after: UserId,
    ) -> anyhow::Result<Vec<Uuid>> {
        Ok(sqlx::query_scalar(
            "SELECT p.user_id FROM imported_people p JOIN users u ON u.id = p.user_id
              WHERE u.is_webhook = 1
                AND NOT EXISTS (SELECT 1 FROM json_each(p.guilds) WHERE value != ?)
                AND NOT EXISTS (SELECT 1 FROM messages m WHERE m.author_id = p.user_id AND m.deleted_at IS NULL)
                AND NOT EXISTS (SELECT 1 FROM space_removals r WHERE r.user_id = p.user_id)
                AND p.user_id > ? ORDER BY p.user_id LIMIT 100",
        )
        .bind(guild)
        .bind(after)
        .fetch_all(&self.pool)
        .await?)
    }

    /// Takes them out, and their deleted messages do not name them any more.
    pub(crate) async fn forget_copied_people(&self, ids: &[Uuid]) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        for head in [
            "UPDATE messages SET author_id = NULL WHERE author_id",
            "DELETE FROM message_repost_authors WHERE author_id",
            "UPDATE private_threads SET made_by = NULL WHERE made_by",
            "DELETE FROM channel_overwrites WHERE target_type = 'member' AND target_id",
            "DELETE FROM category_overwrites WHERE target_type = 'member' AND target_id",
            "DELETE FROM discord_id_overrides WHERE kind = 4 AND id",
            "DELETE FROM users WHERE id",
        ] {
            delete_by_id(&mut tx, head, ids).await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Whatever is left in the tables of the copy. What was asked to stay away stays away, and
    /// the Space keeps the server's number, because bots were told it.
    pub(crate) async fn end_discord_removal(&self, guild: i64) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        sqlx::query("DELETE FROM discord_imports WHERE guild_id = ?")
            .bind(guild)
            .execute(&mut *tx)
            .await?;
        // Those that never got a channel here.
        sqlx::query("DELETE FROM discord_channels WHERE guild_id = ? AND channel_id IS NULL")
            .bind(guild)
            .execute(&mut *tx)
            .await?;
        let others: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM discord_channels WHERE guild_id != ?)",
        )
        .bind(guild)
        .fetch_one(&mut *tx)
        .await?;
        if !others {
            // Who is banned is still banned for the next copy.
            for sql in [
                "DELETE FROM discord_members WHERE user_id NOT IN (SELECT user_id FROM space_removals)",
                "DELETE FROM discord_vouched",
            ] {
                sqlx::query(sql).execute(&mut *tx).await?;
            }
        }
        for sql in [
            "DELETE FROM discord_objects WHERE guild_id = ?1",
            "DELETE FROM copied_expressions WHERE guild_id = ?1",
            "DELETE FROM copied_emoji_limits WHERE guild_id = ?1",
            "UPDATE imported_people SET guilds =
                (SELECT json_group_array(value) FROM json_each(imported_people.guilds) WHERE value != ?1)
              WHERE EXISTS (SELECT 1 FROM json_each(imported_people.guilds) WHERE value = ?1)",
        ] {
            sqlx::query(sql).bind(guild).execute(&mut *tx).await?;
        }
        sqlx::query("UPDATE discord_removals SET finished_at = ?")
            .bind(now_ms())
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(())
    }
}
