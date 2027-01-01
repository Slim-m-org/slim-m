// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Custom emoji persistence: the deployment's named images.
//!
//! The bytes are not stored here. An emoji points at an `attachments` row by
//! sha256 and reuses that table's on-disk blob, so an image uploaded twice, or
//! one whose bytes already exist because someone attached them to a message,
//! costs one copy. See `migrations/0016_custom_emoji.sql` for why the name and
//! its uniqueness are the only things this table adds.

use super::bot_emoji::is_native_name;
use super::emoji_limit::room_left;
use super::reaction_moves::{is_being_left, order_rename};
use super::{BotEmoji, Store, now_ms};
use crate::ids::{EmojiId, UserId};
use crate::media::{from_hex, to_hex};

/// One custom emoji as a client needs it: the name it is typed by and the id
/// its image is fetched at.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CustomEmoji {
    pub id: String,
    pub name: String,
    /// Hex sha256, the same id an attachment's bytes are fetched by.
    pub sha256: String,
    /// Null once the uploader's account has been deleted.
    pub uploader_id: Option<String>,
    pub created_at: i64,
    /// Whether the image is one that moves.
    pub animated: bool,
    /// Set on an emoji that only one bot writes with.
    pub bot: Option<BotEmoji>,
}

/// Why an upload was refused.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CreateEmojiError {
    /// Another emoji already answers to this name.
    NameTaken,
    /// The bot's own emoji are at their limit.
    Full,
    /// The Space is at the limit its admin set.
    SpaceFull,
}

/// A row of the two reads below, before it is a [`CustomEmoji`].
struct EmojiRow {
    id: EmojiId,
    name: String,
    sha256: Vec<u8>,
    uploader_id: Option<UserId>,
    created_at: i64,
    animated: bool,
    bot_id: Option<UserId>,
    bot_name: Option<String>,
}

impl From<EmojiRow> for CustomEmoji {
    fn from(row: EmojiRow) -> Self {
        Self {
            id: row.id.to_string(),
            name: row.name,
            sha256: to_hex(&row.sha256),
            uploader_id: row.uploader_id.map(|id| id.to_string()),
            created_at: row.created_at,
            animated: row.animated,
            bot: row
                .bot_id
                .zip(row.bot_name)
                .map(|(bot_id, name)| BotEmoji { bot_id, name }),
        }
    }
}

impl Store {
    /// Every custom emoji, oldest first. Unpaginated on purpose: a client needs the whole set to
    /// render any message.
    pub async fn list_custom_emoji(&self) -> anyhow::Result<Vec<CustomEmoji>> {
        let rows = sqlx::query_as!(
            EmojiRow,
            r#"SELECT e.id AS "id!: EmojiId", e.name AS "name!",
                      e.sha256 AS "sha256!", e.uploader_id AS "uploader_id?: UserId",
                      e.created_at AS "created_at!",
                      (e.is_moving OR a.content_type = 'image/gif') AS "animated!: bool",
                      e.bot_id AS "bot_id?: UserId", e.bot_name
               FROM custom_emoji e JOIN attachments a ON a.sha256 = e.sha256
               ORDER BY e.created_at ASC, e.rowid ASC"#
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows.into_iter().map(CustomEmoji::from).collect())
    }

    async fn one_custom_emoji(&self, id: EmojiId) -> anyhow::Result<Option<CustomEmoji>> {
        let row = sqlx::query_as!(
            EmojiRow,
            r#"SELECT e.id AS "id!: EmojiId", e.name AS "name!",
                      e.sha256 AS "sha256!", e.uploader_id AS "uploader_id?: UserId",
                      e.created_at AS "created_at!",
                      (e.is_moving OR a.content_type = 'image/gif') AS "animated!: bool",
                      e.bot_id AS "bot_id?: UserId", e.bot_name
               FROM custom_emoji e JOIN attachments a ON a.sha256 = e.sha256
               WHERE e.id = ?"#,
            id
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(CustomEmoji::from))
    }

    /// The name of the Space's oldest other emoji with exactly these bytes.
    pub async fn other_emoji_with_image(
        &self,
        sha256_hex: &str,
        than: &str,
    ) -> anyhow::Result<Option<String>> {
        let (Some(sha256), Ok(than)) = (from_hex(sha256_hex), than.parse().map(EmojiId)) else {
            return Ok(None);
        };
        let name = sqlx::query_scalar!(
            r#"SELECT name AS "name!" FROM custom_emoji
               WHERE sha256 = ? AND id != ? AND bot_id IS NULL
               ORDER BY created_at, rowid LIMIT 1"#,
            sha256,
            than
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(name)
    }

    /// Why creating an emoji named `name` would be refused right now, or
    /// `None` if it would be accepted.
    ///
    /// Asked before any bytes are written, so a refusal costs nothing and
    /// leaves nothing behind. Advisory by construction: two callers can both find
    /// a name free, which is why [`Store::create_custom_emoji`] asks again inside
    /// its own write transaction and stays the only authority on the answer.
    pub async fn custom_emoji_refusal(
        &self,
        name: &str,
    ) -> anyhow::Result<Option<CreateEmojiError>> {
        let mut conn = self.pool.acquire().await?;
        if is_taken(&mut conn, name).await? {
            return Ok(Some(CreateEmojiError::NameTaken));
        }
        let full = room_left(&mut conn).await? == Some(0);
        Ok(full.then_some(CreateEmojiError::SpaceFull))
    }

    /// Records an emoji against already-written bytes.
    ///
    /// Write-locked, so two concurrent uploads cannot both find a name free and
    /// both write it.
    ///
    /// `uploader` is `None` for the bulk import, which runs from an operator's
    /// shell rather than an authenticated session, so there is no account to
    /// name. The column is already nullable for the account-deletion case, and
    /// a client renders both the same way: nobody to attribute it to.
    pub async fn create_custom_emoji(
        &self,
        id: EmojiId,
        name: &str,
        sha256: &[u8],
        uploader: Option<UserId>,
    ) -> anyhow::Result<Result<CustomEmoji, CreateEmojiError>> {
        let mut tx = self.begin_write().await?;
        let now = now_ms();
        if is_taken(&mut tx, name).await? {
            return Ok(Err(CreateEmojiError::NameTaken));
        }
        if room_left(&mut tx).await? == Some(0) {
            return Ok(Err(CreateEmojiError::SpaceFull));
        }

        sqlx::query!(
            "INSERT INTO custom_emoji (id, name, sha256, uploader_id, created_at)
             VALUES (?, ?, ?, ?, ?)",
            id,
            name,
            sha256,
            uploader,
            now
        )
        .execute(&mut *tx)
        .await?;
        let animated = is_animated(&mut tx, sha256).await?;
        tx.commit().await?;

        Ok(Ok(CustomEmoji {
            id: id.to_string(),
            name: name.to_owned(),
            sha256: to_hex(sha256),
            uploader_id: uploader.map(|id| id.to_string()),
            created_at: now,
            animated,
            bot: None,
        }))
    }

    /// Creates `rows` as one transaction, in order, as many as the Space's limit has room for.
    /// The ones past it are left out; anything else that fails rolls the whole batch back.
    ///
    /// Reuses [`Self::create_custom_emoji`]'s own name check against both the existing
    /// table and the rows already inserted earlier in this same transaction. A taken
    /// name rolls the whole transaction back, naming which index and why so the caller
    /// can report it the way [`refused`] already reports a single refusal.
    ///
    /// [`refused`]: crate::emoji::refused
    pub async fn create_custom_emoji_batch(
        &self,
        rows: Vec<(EmojiId, String, Vec<u8>)>,
        uploader: Option<UserId>,
    ) -> anyhow::Result<Result<Vec<CustomEmoji>, (usize, CreateEmojiError)>> {
        if rows.is_empty() {
            return Ok(Ok(Vec::new()));
        }
        let mut tx = self.begin_write().await?;
        let now = now_ms();

        let mut rows = rows;
        if let Some(room) = room_left(&mut tx).await? {
            rows.truncate(usize::try_from(room).unwrap_or(usize::MAX));
        }
        let mut animated = Vec::with_capacity(rows.len());
        for (index, (id, name, sha256)) in rows.iter().enumerate() {
            if is_taken(&mut tx, name).await? {
                return Ok(Err((index, CreateEmojiError::NameTaken)));
            }
            sqlx::query!(
                "INSERT INTO custom_emoji (id, name, sha256, uploader_id, created_at)
                 VALUES (?, ?, ?, ?, ?)",
                id,
                name,
                sha256,
                uploader,
                now
            )
            .execute(&mut *tx)
            .await?;
            animated.push(is_animated(&mut tx, sha256).await?);
        }
        tx.commit().await?;

        Ok(Ok(rows
            .into_iter()
            .zip(animated)
            .map(|((id, name, sha256), animated)| CustomEmoji {
                id: id.to_string(),
                name,
                sha256: to_hex(&sha256),
                uploader_id: uploader.map(|id| id.to_string()),
                created_at: now,
                animated,
                bot: None,
            })
            .collect()))
    }

    /// Gives an emoji another name, and its reactions with it, which are kept by that name. What
    /// people wrote with the old name stays as they wrote it. `None` for an emoji that is gone and
    /// for a bot's, which only the bot renames.
    ///
    /// Of very many reactions the older ones follow after this returns, in short steps of their
    /// own: see [`super::reaction_moves`].
    pub async fn rename_custom_emoji(
        &self,
        id: EmojiId,
        name: &str,
    ) -> anyhow::Result<Result<Option<CustomEmoji>, CreateEmojiError>> {
        let mut tx = self.begin_write().await?;
        let old = sqlx::query_scalar!(
            "SELECT name FROM custom_emoji WHERE id = ? AND bot_id IS NULL",
            id
        )
        .fetch_optional(&mut *tx)
        .await?;
        let Some(old) = old else {
            return Ok(Ok(None));
        };
        let mut have_moved = true;
        if old != name {
            if is_taken(&mut tx, name).await? {
                return Ok(Err(CreateEmojiError::NameTaken));
            }
            sqlx::query!("UPDATE custom_emoji SET name = ? WHERE id = ?", name, id)
                .execute(&mut *tx)
                .await?;
            have_moved = order_rename(&mut tx, (&old, name), now_ms()).await?;
        }
        tx.commit().await?;
        if !have_moved {
            let store = self.clone();
            crate::sleep::work::spawn("clean_up", async move { store.move_the_rest().await });
        }
        Ok(Ok(self.one_custom_emoji(id).await?))
    }

    /// [`Store::finish_reaction_moves`] with nobody waiting for it. What fails is taken up again
    /// by the next rename or the next start.
    pub async fn move_the_rest(&self) {
        if let Err(error) = self.finish_reaction_moves().await {
            tracing::warn!(%error, "some reactions still have the old name of their emoji");
        }
    }

    /// The bytes the emoji of this name points at, or None if no emoji
    /// answers to it. The bulk import asks this to tell "already imported"
    /// from "this name belongs to a different image".
    pub async fn custom_emoji_sha256_by_name(&self, name: &str) -> anyhow::Result<Option<Vec<u8>>> {
        let row = sqlx::query!(
            r#"SELECT sha256 AS "sha256!" FROM custom_emoji WHERE name = ?"#,
            name
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.sha256))
    }

    /// The bytes an emoji points at, or None if no such emoji exists.
    pub async fn custom_emoji_sha256(&self, id: EmojiId) -> anyhow::Result<Option<Vec<u8>>> {
        let row = sqlx::query!(
            r#"SELECT sha256 AS "sha256!" FROM custom_emoji WHERE id = ?"#,
            id
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.sha256))
    }

    /// Removes an emoji, a bot's too. `None` when there was none, so a repeated delete is
    /// idempotent rather than an error, and otherwise whether it was the Space's.
    ///
    /// The bytes are left behind deliberately: another emoji or a message may
    /// reference the same hash, and the orphan sweep is what reclaims a hash
    /// nothing points at any more. A soundboard clip showing it loses its emoji.
    pub async fn delete_custom_emoji(&self, id: EmojiId) -> anyhow::Result<Option<bool>> {
        let mut tx = self.begin_write().await?;
        let in_space = sqlx::query_scalar!(
            r#"DELETE FROM custom_emoji WHERE id = ? RETURNING bot_id IS NULL AS "in_space!: bool""#,
            id
        )
        .fetch_optional(&mut *tx)
        .await?;
        let shown_as = id.to_string();
        sqlx::query!(
            "UPDATE soundboard_clips SET emoji = NULL WHERE emoji = ?",
            shown_as
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(in_space)
    }
}

/// Whether another emoji has this name, or had it until just now and its reactions still do.
/// Those of bots are kept from the Space for good.
pub(super) async fn is_taken(
    conn: &mut sqlx::SqliteConnection,
    name: &str,
) -> Result<bool, sqlx::Error> {
    if is_native_name(name) {
        return Ok(true);
    }
    let held = sqlx::query_scalar!("SELECT COUNT(*) FROM custom_emoji WHERE name = ?", name)
        .fetch_one(&mut *conn)
        .await?;
    Ok(held > 0 || is_being_left(conn, name).await?)
}

async fn is_animated(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    sha256: &[u8],
) -> Result<bool, sqlx::Error> {
    let kind = sqlx::query_scalar!(
        "SELECT content_type FROM attachments WHERE sha256 = ?",
        sha256
    );
    let kind = kind.fetch_optional(&mut **tx).await?;
    Ok(kind.as_deref() == Some("image/gif"))
}
