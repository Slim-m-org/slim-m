// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The `#general` every Space begins with. Beside the channels of a copied server it is a second,
//! empty one, so it makes way for them unless somebody did anything with it.

use slimm_discord::ids::Snowflake;
use sqlx::{AssertSqlSafe, SqliteConnection};

use super::structure::note_here;
use crate::ids::ChannelId;
use crate::store::{Store, now_ms};

const KIND: &str = "starting_channel";

impl Store {
    /// Closes the channel this Space began with if nobody ever used or changed it, and nothing
    /// points to it. For a caller that knows of another one everybody sees.
    pub(crate) async fn close_starting_channel(
        &self,
        guild: Snowflake,
    ) -> anyhow::Result<Option<ChannelId>> {
        let mut tx = self.begin_write().await?;
        let Some(channel) = as_it_was_made(&mut tx).await? else {
            return Ok(None);
        };
        if is_known_somewhere(&mut tx, channel).await? {
            return Ok(None);
        }
        sqlx::query("UPDATE channels SET deleted_at = ? WHERE id = ?")
            .bind(now_ms())
            .bind(channel)
            .execute(&mut *tx)
            .await?;
        note_here(&mut tx, (KIND, guild), guild, channel.0).await?;
        tx.commit().await?;
        Ok(Some(channel))
    }

    /// Opens it again when its copied server goes, unless the Space has a text channel of its own.
    pub(crate) async fn reopen_starting_channel(
        &self,
        guild: i64,
    ) -> anyhow::Result<Option<ChannelId>> {
        let mut tx = self.begin_write().await?;
        let noted: Option<String> = sqlx::query_scalar(
            "SELECT json_extract(raw, '$.id') FROM discord_objects WHERE kind = ? AND guild_id = ?",
        )
        .bind(KIND)
        .bind(guild)
        .fetch_optional(&mut *tx)
        .await?;
        let Some(channel) = noted.and_then(|id| id.parse().ok()).map(ChannelId) else {
            return Ok(None);
        };
        let opened = sqlx::query(
            "UPDATE channels SET deleted_at = NULL,
                    category_id = (SELECT id FROM channel_categories k
                                    WHERE k.id = channels.category_id AND k.deleted_at IS NULL)
              WHERE id = ? AND deleted_at IS NOT NULL
                AND NOT EXISTS (SELECT 1 FROM channels c
                                 WHERE c.deleted_at IS NULL AND c.kind = 'text'
                                   AND c.parent_message_id IS NULL AND c.private_under IS NULL
                                   AND NOT EXISTS (SELECT 1 FROM discord_channels d WHERE d.channel_id = c.id))",
        )
        .bind(channel)
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok((opened.rows_affected() == 1).then_some(channel))
    }
}

/// The channel that was made together with the everyone role, if its settings are still those.
async fn as_it_was_made(conn: &mut SqliteConnection) -> anyhow::Result<Option<ChannelId>> {
    Ok(sqlx::query_scalar(
        "SELECT c.id FROM channels c JOIN roles r ON r.is_everyone = 1 AND r.created_at = c.created_at
          WHERE c.name = 'general' AND c.kind = 'text' AND c.topic IS NULL AND c.position = 0
            AND c.category_id IS (SELECT id FROM channel_categories
                                   WHERE name = 'Text' AND deleted_at IS NULL ORDER BY position LIMIT 1)
            -- Once a copy took an empty section away, a channel with none was moved out of it.
            AND (c.category_id IS NOT NULL OR NOT EXISTS
                  (SELECT 1 FROM discord_objects WHERE kind = 'starting_section'))
            AND c.slow_mode_seconds = 0 AND c.join_muted = 0 AND c.canvas_enabled = 0
            AND c.voice_enabled = 0 AND c.creates_rooms = 0 AND c.user_limit = 0
            AND c.default_notification = 'everything' AND c.deleted_at IS NULL
            AND NOT EXISTS (SELECT 1 FROM channel_seq_counters s WHERE s.channel_id = c.id AND s.next_seq > 1)",
    )
    .fetch_optional(conn)
    .await?)
}

/// Whether any row names the channel: a message, a rule, a webhook, an invite, a module, a setting.
/// The tables come from the schema, so one that is added later counts as well.
async fn is_known_somewhere(
    conn: &mut SqliteConnection,
    channel: ChannelId,
) -> anyhow::Result<bool> {
    // What every channel has, and that somebody looked at it.
    let places: Vec<(String, String)> = sqlx::query_as(
        r#"SELECT t.name, f."from" FROM sqlite_schema t JOIN pragma_foreign_key_list(t.name) f
            WHERE t.type = 'table' AND f."table" = 'channels'
              AND t.name NOT IN ('channel_seq_counters', 'read_states')"#,
    )
    .fetch_all(&mut *conn)
    .await?;
    for (table, column) in places {
        let sql = format!(r#"SELECT EXISTS (SELECT 1 FROM "{table}" WHERE "{column}" = ?)"#);
        let is_named: bool = sqlx::query_scalar(AssertSqlSafe(sql))
            .bind(channel)
            .fetch_one(&mut *conn)
            .await?;
        if is_named {
            return Ok(true);
        }
    }
    Ok(sqlx::query_scalar(
        "SELECT EXISTS (SELECT 1 FROM moderation_audit_log WHERE channel_id = ?1)
             OR EXISTS (SELECT 1 FROM interactions WHERE channel_id = ?1)
             OR EXISTS (SELECT 1 FROM module_settings WHERE instr(value, ?2) > 0)
             OR EXISTS (SELECT 1 FROM module_kv WHERE instr(key, ?2) > 0 OR instr(value, ?2) > 0)",
    )
    .bind(channel)
    .bind(channel.to_string())
    .fetch_one(conn)
    .await?)
}
