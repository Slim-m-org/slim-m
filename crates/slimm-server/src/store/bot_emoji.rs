// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji that belong to one bot: only it writes with them, and nobody is offered them.
//!
//! They live in the table of the Space's emoji, because whoever reads a message has to find both
//! by the name in its text. That name is [`native_name`], which a person does not type by chance.
//! What the bot calls the emoji is kept beside it and is the only one the bot ever sees.

use sqlx::SqliteConnection;

use super::emoji::CreateEmojiError;
use super::reaction_keys::spellings;
use super::removals::bot_must_be_here;
use super::{Store, now_ms};
use crate::emoji::{MAX_NAME_LEN, normalize_name};
use crate::ids::{EmojiId, MessageId, UserId};

/// Most emoji one bot may keep. Discord allows 2000, but every client reads the whole list.
pub const MAX_EMOJI_PER_BOT: i64 = 300;
/// Most that all bots may keep together.
pub const MAX_EMOJI_OF_BOTS: i64 = 1000;

/// In front of the digits at the end of a native name, so that no name of a person's, who may well
/// write the time or a hash there, looks like one.
const MARK: &str = "_z";
/// Hex digits at the end of a native name, from the random part of the id.
const DIGITS: usize = 10;

/// Whose an emoji is, and what that bot calls it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BotEmoji {
    pub bot_id: UserId,
    pub name: String,
}

/// How a request names an emoji.
#[derive(Debug, Clone, Copy)]
pub enum EmojiKey<'a> {
    Name(&'a str),
    Id(EmojiId),
}

/// What text and reactions hold for the emoji `id` that its bot calls `name`.
pub fn native_name(id: EmojiId, name: &str) -> String {
    let mut native = normalize_name(name).unwrap_or_default();
    native.truncate(MAX_NAME_LEN - DIGITS - MARK.len());
    let id = id.0.simple().to_string();
    format!("{native}{MARK}{}", &id[id.len() - DIGITS..])
}

/// Whether `name` is of the kind a bot's emoji have. The Space's never get one: old messages keep
/// the name after the bot is gone, and would show the Space's picture in its place.
pub(crate) fn is_native_name(name: &str) -> bool {
    let is_digit = |byte: &u8| matches!(byte, b'0'..=b'9' | b'a'..=b'f');
    name.len().checked_sub(DIGITS).is_some_and(|at| {
        let (front, end) = name.as_bytes().split_at(at);
        front.ends_with(MARK.as_bytes()) && end.iter().all(is_digit)
    })
}

impl Store {
    /// Why a bot may not add an emoji of this name now, asked before any bytes are written.
    pub async fn bot_emoji_refusal(
        &self,
        bot: UserId,
        name: &str,
    ) -> anyhow::Result<Option<CreateEmojiError>> {
        Ok(refusal(&mut *self.pool.acquire().await?, bot, name).await?)
    }

    /// Records an emoji of `bot` against bytes that are already written.
    pub async fn create_bot_emoji(
        &self,
        id: EmojiId,
        (bot, name): (UserId, &str),
        sha256: &[u8],
    ) -> anyhow::Result<Result<(), CreateEmojiError>> {
        let mut tx = self.begin_write().await?;
        bot_must_be_here(&mut tx, bot).await?;
        if let Some(refused) = refusal(&mut tx, bot, name).await? {
            return Ok(Err(refused));
        }
        let (native, now) = (native_name(id, name), now_ms());
        sqlx::query!(
            "INSERT INTO custom_emoji
                 (id, name, sha256, uploader_id, created_at, bot_id, bot_name)
             VALUES (?1, ?2, ?3, ?4, ?5, ?4, ?6)",
            id,
            native,
            sha256,
            bot,
            now,
            name
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(Ok(()))
    }

    /// Changes what a bot calls its emoji. What was written with it keeps showing it. `false` for
    /// one that is not this bot's.
    pub async fn rename_bot_emoji(
        &self,
        bot: UserId,
        id: EmojiId,
        name: &str,
    ) -> anyhow::Result<Result<bool, CreateEmojiError>> {
        let mut tx = self.begin_write().await?;
        let holder = holder(&mut tx, bot, name).await?;
        if holder.is_some_and(|holder| holder != id) {
            return Ok(Err(CreateEmojiError::NameTaken));
        }
        let renamed = sqlx::query!(
            "UPDATE custom_emoji SET bot_name = ? WHERE id = ? AND bot_id = ?",
            name,
            id,
            bot
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(Ok(renamed.rows_affected() > 0))
    }

    /// Removes one emoji of `bot`; the sweep of unused files takes its picture.
    pub async fn delete_bot_emoji(&self, bot: UserId, id: EmojiId) -> anyhow::Result<bool> {
        let gone = sqlx::query!(
            "DELETE FROM custom_emoji WHERE id = ? AND bot_id = ?",
            id,
            bot
        )
        .execute(&self.writer)
        .await?;
        Ok(gone.rows_affected() > 0)
    }

    /// Removes every emoji of a bot that leaves by itself.
    pub async fn delete_emoji_of_bot(&self, bot: UserId) -> anyhow::Result<bool> {
        Ok(drop_emoji_of_bot(&mut *self.writer.acquire().await?, bot).await?)
    }

    /// Whose emoji `key` names: the outer `None` when there is no such emoji, the inner one when
    /// it is the Space's.
    pub async fn emoji_owner(&self, key: EmojiKey<'_>) -> anyhow::Result<Option<Option<UserId>>> {
        let (name, id) = match key {
            EmojiKey::Name(name) => (Some(name), None),
            EmojiKey::Id(id) => (None, Some(id)),
        };
        let owner = sqlx::query_scalar!(
            r#"SELECT bot_id AS "bot_id: UserId" FROM custom_emoji WHERE name = ?1
               UNION ALL
               SELECT bot_id FROM custom_emoji WHERE id = ?2"#,
            name,
            id
        );
        Ok(owner.fetch_optional(&self.pool).await?)
    }

    /// Whether somebody has already reacted to `message` with `emoji`, under either of its keys.
    pub async fn has_reaction(&self, message: MessageId, emoji: &str) -> anyhow::Result<bool> {
        let mut conn = self.pool.acquire().await?;
        let [_, other] = spellings(&mut conn, emoji).await?;
        let found = sqlx::query_scalar!(
            r#"SELECT EXISTS (SELECT 1 FROM reactions WHERE message_id = ? AND emoji IN (?, ?))
               AS "found!: bool""#,
            message,
            emoji,
            other
        );
        Ok(found.fetch_one(&mut *conn).await?)
    }
}

/// Removes the emoji of a bot that goes, inside the caller's transaction.
pub(super) async fn drop_emoji_of_bot(
    conn: &mut SqliteConnection,
    bot: UserId,
) -> Result<bool, sqlx::Error> {
    let gone = sqlx::query!("DELETE FROM custom_emoji WHERE bot_id = ?", bot)
        .execute(conn)
        .await?;
    Ok(gone.rows_affected() > 0)
}

async fn refusal(
    conn: &mut SqliteConnection,
    bot: UserId,
    name: &str,
) -> Result<Option<CreateEmojiError>, sqlx::Error> {
    let counted = sqlx::query!(
        r#"SELECT COUNT(*) AS "everybodys!: i64",
                  COALESCE(SUM(bot_id = ?), 0) AS "own!: i64"
           FROM custom_emoji WHERE bot_id IS NOT NULL"#,
        bot
    )
    .fetch_one(&mut *conn)
    .await?;
    if counted.own >= MAX_EMOJI_PER_BOT || counted.everybodys >= MAX_EMOJI_OF_BOTS {
        return Ok(Some(CreateEmojiError::Full));
    }
    let taken = holder(conn, bot, name).await?.is_some();
    Ok(taken.then_some(CreateEmojiError::NameTaken))
}

/// The emoji a bot already calls `name`.
async fn holder(
    conn: &mut SqliteConnection,
    bot: UserId,
    name: &str,
) -> Result<Option<EmojiId>, sqlx::Error> {
    sqlx::query_scalar!(
        r#"SELECT id AS "id!: EmojiId" FROM custom_emoji WHERE bot_id = ? AND bot_name = ?"#,
        bot,
        name
    )
    .fetch_optional(conn)
    .await
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_native_name_can_be_written_in_text_and_is_nobody_elses() {
        let id = EmojiId("0190f1c2-7a3b-7c3e-8f00-1234567890ab".parse().unwrap());
        assert_eq!(native_name(id, "Record"), "record_z34567890ab");
        let long = native_name(id, &"a".repeat(32));
        assert_eq!((long.len(), &long[20..]), (32, "_z34567890ab"));
        assert_eq!(normalize_name(&long).as_deref(), Ok(long.as_str()));
        // Longer than a name may be here, which no name of Discord's is.
        assert_eq!(native_name(id, &"a".repeat(40)), "_z34567890ab");
        for bots in ["record_z34567890ab", &long, "_z34567890ab"] {
            assert!(is_native_name(bots), "{bots}");
        }
        for persons in [
            "record_1766490000",
            "blob_z34567890a",
            "z34567890ab",
            "z_34567890zz",
            "é",
        ] {
            assert!(!is_native_name(persons), "{persons}");
        }
    }
}
