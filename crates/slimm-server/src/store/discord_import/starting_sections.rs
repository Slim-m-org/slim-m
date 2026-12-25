// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The "Text" and "Voice" sections every Space begins with. Above the sections of a copied server
//! they are two empty headings, so each makes way unless somebody did anything with it.

use slimm_discord::ids::Snowflake;
use sqlx::{AssertSqlSafe, SqliteConnection};

use super::structure::note_here;
use crate::ids::ChannelCategoryId;
use crate::store::{Store, now_ms};

const KIND: &str = "starting_section";

/// As the migration that brought sections made them; it alone gives a section no creation time.
const AS_MADE: &str = "SELECT id, name, position FROM channel_categories
    WHERE created_at = 0 AND deleted_at IS NULL AND parent_id IS NULL AND permissions_synced = 0
      AND ((name = 'Text' AND position = 0) OR (name = 'Voice' AND position = 1))";

impl Store {
    /// Removes each starting section that holds nothing and was never renamed, moved or given
    /// rights, and says which. For a caller that knows the copy brought something everybody sees.
    pub(crate) async fn close_starting_sections(
        &self,
        guild: Snowflake,
    ) -> anyhow::Result<Vec<String>> {
        let mut tx = self.begin_write().await?;
        let made: Vec<(ChannelCategoryId, String, i64)> =
            sqlx::query_as(AS_MADE).fetch_all(&mut *tx).await?;
        let mut closed = Vec::new();
        for (id, name, position) in made {
            if is_used(&mut tx, id).await? {
                continue;
            }
            sqlx::query("UPDATE channel_categories SET deleted_at = ? WHERE id = ?")
                .bind(now_ms())
                .bind(id)
                .execute(&mut *tx)
                .await?;
            let number = Snowflake(guild.0 + position.unsigned_abs());
            note_here(&mut tx, (KIND, guild), number, id.0).await?;
            closed.push(name);
        }
        tx.commit().await?;
        Ok(closed)
    }

    /// Brings them back when their copied server goes, unless the Space has made sections of its
    /// own by then. Answers whether any came back.
    pub(crate) async fn reopen_starting_sections(&self, guild: i64) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let has_own: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM channel_categories g
              WHERE g.deleted_at IS NULL AND g.created_at != 0 AND NOT EXISTS
                (SELECT 1 FROM discord_objects d WHERE d.kind = 'category_here'
                    AND replace(json_extract(d.raw, '$.id'), '-', '') = lower(hex(g.id))))",
        )
        .fetch_one(&mut *tx)
        .await?;
        if has_own {
            return Ok(false);
        }
        let noted: Vec<String> = sqlx::query_scalar(
            "SELECT json_extract(raw, '$.id') FROM discord_objects WHERE kind = ? AND guild_id = ?",
        )
        .bind(KIND)
        .bind(guild)
        .fetch_all(&mut *tx)
        .await?;
        let mut any = false;
        for id in noted.iter().filter_map(|id| id.parse().ok()) {
            let opened =
                sqlx::query("UPDATE channel_categories SET deleted_at = NULL WHERE id = ?")
                    .bind(ChannelCategoryId(id))
                    .execute(&mut *tx)
                    .await?;
            any |= opened.rows_affected() == 1;
        }
        tx.commit().await?;
        Ok(any)
    }
}

/// Whether a live channel is filed in the section, or any other row names it: a rule, a mute, a
/// sub-section, a module, or a change to it that was taken back since. A deleted channel keeps its
/// section's id and does not count.
async fn is_used(conn: &mut SqliteConnection, section: ChannelCategoryId) -> anyhow::Result<bool> {
    let places: Vec<(String, String)> = sqlx::query_as(
        r#"SELECT t.name, f."from" FROM sqlite_schema t JOIN pragma_foreign_key_list(t.name) f
            WHERE t.type = 'table' AND f."table" = 'channel_categories' AND t.name != 'channels'"#,
    )
    .fetch_all(&mut *conn)
    .await?;
    for (table, column) in places {
        let sql = format!(r#"SELECT EXISTS (SELECT 1 FROM "{table}" WHERE "{column}" = ?)"#);
        let is_named: bool = sqlx::query_scalar(AssertSqlSafe(sql))
            .bind(section)
            .fetch_one(&mut *conn)
            .await?;
        if is_named {
            return Ok(true);
        }
    }
    Ok(sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM channels WHERE category_id = ?1 AND deleted_at IS NULL)
             OR EXISTS (SELECT 1 FROM admin_audit_log WHERE target_id = ?2)
             OR EXISTS (SELECT 1 FROM module_settings WHERE instr(value, ?2) > 0)
             OR EXISTS (SELECT 1 FROM module_kv WHERE instr(key, ?2) > 0 OR instr(value, ?2) > 0)",
    )
    .bind(section)
    .bind(section.to_string())
    .fetch_one(conn)
    .await?)
}
