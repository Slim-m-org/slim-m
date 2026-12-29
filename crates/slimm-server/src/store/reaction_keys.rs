// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The two keys a custom emoji's reactions are stored under.
//!
//! One given here is kept under the emoji's `:name:`. One copied from Discord or Slack is kept
//! under its id, which follows a rename by itself, and older rows given by pressing such a chip
//! are too. Everybody is told the `:name:`, since that is all an app can draw, so every read joins
//! the two and counts a person once.

use sqlx::SqliteConnection;

use super::Store;

/// Joins each reaction `r` to the emoji its key is the id of, if it is one.
macro_rules! emoji_by_id {
    () => {
        " LEFT JOIN custom_emoji e ON e.id = unhex(replace(r.emoji, '-', '')) "
    };
}

/// The key the reaction `r` is told as.
macro_rules! shown_key {
    () => {
        "COALESCE(':' || e.name || ':', r.emoji)"
    };
}

/// Leaves out a reaction under the id of an emoji that is gone, which no app could draw.
macro_rules! emoji_is_here {
    () => {
        " (e.id IS NOT NULL OR length(unhex(replace(r.emoji, '-', ''))) IS NOT 16) "
    };
}

pub(super) use {emoji_by_id, emoji_is_here, shown_key};

/// The keys reactions with `key`'s emoji may be stored under, the one it is told as first. Both
/// are `key` itself for anything but a custom emoji that is here.
pub(super) async fn spellings(
    conn: &mut SqliteConnection,
    key: &str,
) -> Result<[String; 2], sqlx::Error> {
    let name = key
        .strip_prefix(':')
        .and_then(|rest| rest.strip_suffix(':'));
    let same = || [key.to_owned(), key.to_owned()];
    if let Some(name) = name {
        let id: Option<uuid::Uuid> =
            sqlx::query_scalar("SELECT id FROM custom_emoji WHERE name = ?")
                .bind(name)
                .fetch_optional(conn)
                .await?;
        return Ok(id.map_or_else(same, |id| [key.to_owned(), id.to_string()]));
    }
    let Ok(id) = uuid::Uuid::parse_str(key) else {
        return Ok(same());
    };
    let name: Option<String> = sqlx::query_scalar("SELECT name FROM custom_emoji WHERE id = ?")
        .bind(id)
        .fetch_optional(conn)
        .await?;
    Ok(name.map_or_else(same, |name| [format!(":{name}:"), id.to_string()]))
}

impl Store {
    /// The key everybody is told a reaction under `key` by.
    pub async fn shown_reaction_key(&self, key: &str) -> anyhow::Result<String> {
        let mut conn = self.pool.acquire().await?;
        let [shown, _] = spellings(&mut conn, key).await?;
        Ok(shown)
    }
}
