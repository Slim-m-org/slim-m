// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji of other Discord servers that copied messages hold. They are drawn where a message has
//! one and are nobody's to write with, so each is told of as an emoji of a bot that nobody is.

use std::collections::HashMap;

use serde_json::json;
use uuid::Uuid;

use super::{BotEmoji, CustomEmoji, Store};
use crate::ids::{EmojiId, MessageId, UserId};
use crate::media::to_hex;

/// As many as bots may have together, since every app reads the whole list. An app asks for the
/// picture of any other one by its name.
const LISTED: i64 = 1000;

/// Counts written in one go, while others wait to write.
const COUNTS_AT_ONCE: usize = 500;

/// Whose these emoji are: no account ever has this id.
const NOBODY: UserId = UserId(Uuid::nil());

/// What Discord knows an emoji by that is written `name` here.
#[derive(Debug, Clone, sqlx::FromRow)]
pub(crate) struct DiscordsEmoji {
    pub name: String,
    pub snowflake: i64,
    pub sent_name: String,
    pub animated: bool,
}

impl Store {
    /// `text` that somebody writes now, in place of `before` if it is an edit, or `None` when it
    /// may stay: emoji of other servers are written by their plain names in it.
    pub(crate) async fn without_copied_emoji(
        &self,
        text: &str,
        before: &str,
    ) -> anyhow::Result<Option<String>> {
        let known = self.copied_emoji_named(&native_names_in(text)).await?;
        Ok((!known.is_empty()).then(|| with_plain_names(text, before, &known)))
    }

    /// Those that stand in the most messages `reader` may read: the names and pictures of the
    /// others would tell what is said where they may not look.
    pub(crate) async fn list_copied_emoji(
        &self,
        reader: UserId,
    ) -> anyhow::Result<Vec<CustomEmoji>> {
        let has_any = sqlx::query_scalar("SELECT EXISTS (SELECT 1 FROM copied_emoji_places)");
        if !has_any.fetch_one(&self.pool).await? {
            return Ok(Vec::new());
        }
        let seen = self.visible_channels(reader).await?;
        let seen: Vec<String> = seen.iter().map(|c| to_hex(c.id.0.as_bytes())).collect();
        type Row = (EmojiId, String, Vec<u8>, String, i64, bool);
        let rows: Vec<Row> = sqlx::query_as(
            "SELECT c.id, c.name, c.sha256, c.sent_name, a.created_at,
                    c.animated AND a.content_type IN ('image/gif', 'image/webp')
               FROM (SELECT snowflake, SUM(uses) AS uses FROM copied_emoji_places
                      WHERE channel_id IN (SELECT unhex(value) FROM json_each(?))
                      GROUP BY snowflake) p
               JOIN copied_emoji c ON c.snowflake = p.snowflake
               JOIN attachments a ON a.sha256 = c.sha256
              ORDER BY p.uses DESC, c.snowflake LIMIT ?",
        )
        .bind(serde_json::to_string(&seen)?)
        .bind(LISTED)
        .fetch_all(&self.pool)
        .await?;
        let rows = rows.into_iter();
        Ok(rows
            .map(
                |(id, name, sha256, sent_name, created_at, animated)| CustomEmoji {
                    id: id.to_string(),
                    name,
                    sha256: to_hex(&sha256),
                    uploader_id: None,
                    created_at,
                    animated,
                    bot: Some(BotEmoji {
                        bot_id: NOBODY,
                        name: sent_name,
                    }),
                },
            )
            .collect())
    }

    /// Counts in how many messages of which channel each stands, and forgets those that stand in
    /// none any more; the sweep of unused files takes their pictures.
    pub(crate) async fn count_copied_emoji(&self) -> anyhow::Result<()> {
        sqlx::query(
            "DELETE FROM copied_emoji WHERE NOT EXISTS
               (SELECT 1 FROM copied_emoji_uses u WHERE u.snowflake = copied_emoji.snowflake)",
        )
        .execute(&self.writer)
        .await?;
        type Count = (i64, Uuid, i64);
        // Every use is looked at, so nobody who writes waits for this.
        let now: Vec<Count> = sqlx::query_as(
            "SELECT u.snowflake, COALESCE(hangs_off.channel_id, m.channel_id) AS place, COUNT(*)
               FROM copied_emoji_uses u
               JOIN messages m ON m.id = u.message_id
               JOIN channels c ON c.id = m.channel_id
               LEFT JOIN messages hangs_off ON hangs_off.id = c.parent_message_id
              GROUP BY u.snowflake, place",
        )
        .fetch_all(&self.pool)
        .await?;
        let before: Vec<Count> =
            sqlx::query_as("SELECT snowflake, channel_id, uses FROM copied_emoji_places")
                .fetch_all(&self.pool)
                .await?;
        let before = before.into_iter().map(|(id, place, n)| ((id, place), n));
        let mut before: HashMap<(i64, Uuid), i64> = before.collect();
        let mut changed = now;
        changed.retain(|(id, place, uses)| before.remove(&(*id, *place)) != Some(*uses));
        let is_fewer = !before.is_empty();
        changed.extend(before.into_keys().map(|(id, place)| (id, place, 0)));
        for some in changed.chunks(COUNTS_AT_ONCE) {
            let some: Vec<_> = some
                .iter()
                .map(|(id, place, uses)| json!([id, to_hex(place.as_bytes()), uses]))
                .collect();
            sqlx::query(
                "INSERT INTO copied_emoji_places (snowflake, channel_id, uses)
                 SELECT value ->> 0, unhex(value ->> 1), value ->> 2 FROM json_each(?)
                  WHERE EXISTS (SELECT 1 FROM copied_emoji WHERE snowflake = value ->> 0)
                 ON CONFLICT DO UPDATE SET uses = excluded.uses",
            )
            .bind(serde_json::to_string(&some)?)
            .execute(&self.writer)
            .await?;
        }
        if is_fewer {
            sqlx::query("DELETE FROM copied_emoji_places WHERE uses = 0")
                .execute(&self.writer)
                .await?;
        }
        Ok(())
    }

    /// The bytes of the one with this id or name.
    pub(crate) async fn copied_emoji_sha256(&self, key: &str) -> anyhow::Result<Option<Vec<u8>>> {
        let id = Uuid::parse_str(key).ok();
        let found: Option<Option<Vec<u8>>> = match id {
            Some(id) => sqlx::query_scalar("SELECT sha256 FROM copied_emoji WHERE id = ?").bind(id),
            None => sqlx::query_scalar("SELECT sha256 FROM copied_emoji WHERE name = ?").bind(key),
        }
        .fetch_optional(&self.pool)
        .await?;
        Ok(found.flatten())
    }

    /// Whether `message` was copied with a reaction under the key `:name:` of one of these.
    pub(crate) async fn has_copied_reaction(
        &self,
        message: MessageId,
        name: &str,
    ) -> anyhow::Result<bool> {
        let found = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM imported_reactions r
                             WHERE r.message_id = ?1 AND r.emoji = ':' || ?2 || ':')
                AND EXISTS (SELECT 1 FROM copied_emoji WHERE name = ?2)",
        );
        let found = found.bind(message).bind(name);
        Ok(found.fetch_one(&self.pool).await?)
    }

    /// Takes the picture away for good; where it stands, apps show that it was removed.
    pub(crate) async fn remove_copied_emoji(&self, id: EmojiId) -> anyhow::Result<bool> {
        let done = sqlx::query(
            "UPDATE copied_emoji SET sha256 = NULL, is_gone = 1 WHERE id = ? AND sha256 IS NOT NULL",
        );
        let done = done.bind(id).execute(&self.writer).await?;
        Ok(done.rows_affected() > 0)
    }

    /// What Discord knows those of these `names` by.
    pub(crate) async fn copied_emoji_named(
        &self,
        names: &[&str],
    ) -> anyhow::Result<Vec<DiscordsEmoji>> {
        if names.is_empty() {
            return Ok(Vec::new());
        }
        let found = sqlx::query_as(
            "SELECT name, snowflake, sent_name, animated FROM copied_emoji
              WHERE name IN (SELECT value FROM json_each(?))",
        );
        let found = found.bind(serde_json::to_string(names)?);
        Ok(found.fetch_all(&self.pool).await?)
    }
}

/// The names in `text` that emoji of bots and of other servers have, each once.
pub(crate) fn native_names_in(text: &str) -> Vec<&str> {
    let mut found: Vec<&str> = Vec::new();
    // Between two colons, either of which may belong to the next one too.
    for name in text.split(':') {
        if super::bot_emoji::is_native_name(name) && !found.contains(&name) {
            found.push(name);
        }
    }
    found
}

/// `text` with `emoji` by their plain names, except those that stand in `before`.
fn with_plain_names(text: &str, before: &str, emoji: &[DiscordsEmoji]) -> String {
    let mut out = text.to_owned();
    for one in emoji {
        let written = format!(":{}:", one.name);
        if !before.contains(&written) {
            out = out.replace(&written, &format!(":{}:", one.sent_name));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_are_found_between_colons_and_written_plainly_unless_they_were_there() {
        let text = "a:kekw_z0123456789::kekw_z0123456789: :plain: :x_z0123:";
        assert_eq!(native_names_in(text), ["kekw_z0123456789"]);
        let emoji = [DiscordsEmoji {
            name: "kekw_z0123456789".to_owned(),
            snowflake: 1,
            sent_name: "KEKW".to_owned(),
            animated: false,
        }];
        assert_eq!(
            with_plain_names(text, "", &emoji),
            "a:KEKW::KEKW: :plain: :x_z0123:"
        );
        assert_eq!(with_plain_names(text, text, &emoji), text);
    }
}
