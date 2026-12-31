// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Emoji of other Discord servers in copied messages: which ones there are, and writing messages
//! anew once it is known whether an emoji has a picture. Triggers of migration 0499 say which
//! messages to look at, so an end in the middle loses nothing.

use std::collections::{HashMap, HashSet};

use serde_json::{Map, Value, json};
use slimm_discord::ids::Snowflake;
use slimm_discord::inbound::{STICKERS, id as number_of, list, sticker_line, with_sticker_line};
use slimm_slack_reader::TIMELESS;
use sqlx::{Sqlite, Transaction};
use uuid::Uuid;

use super::emoji_reactions::bring_reactions;
use super::emoji_words::{SentEmoji, as_name, emoji_in, with_emoji};
use super::late_emoji::{OwnEmoji, own_emoji};
use super::names_out::{Rewrite, rewrite_message};
use super::{CARD_TEXTS, FORWARDED_TEXT, StoredFile, TEXT, from_column, to_column};
use crate::ids::{ChannelId, EmojiId, MessageId};
use crate::store::attachment_originals::insert_attachment;
use crate::store::bot_emoji::native_name;
use crate::store::{DetachedForward, Store, now_ms};

/// Kept messages looked through in one step.
const WALKED_AT_ONCE: i64 = 1000;
/// Pictures of more than these are not asked for: anybody can write numbers nobody ever used.
const MOST: i64 = 10_000;
/// Then an emoji that cannot be fetched counts as gone; with the growing waits, after four days.
const TRIES: i64 = 14;
/// After so many a fault is no short one: a copy asks eight times at most, and hours lie between
/// the others.
pub(crate) const STUBBORN: i64 = 10;
const MINUTE_MS: i64 = 60_000;
const LONGEST_WAIT_MS: i64 = 24 * 60 * MINUTE_MS;

/// The number of an emoji or a person that is no longer than this is made up, as those of Slack's are, or was
/// typed: Discord has given none out that is this small.
pub(crate) fn is_discords(id: Snowflake) -> bool {
    id.0 >= TIMELESS
}

/// An emoji of another server, as far as it is known here.
#[derive(Debug, Clone, sqlx::FromRow)]
pub(crate) struct CopiedEmojiRow {
    pub(super) snowflake: i64,
    /// What text and reactions hold for it.
    pub name: String,
    pub animated: bool,
    pub has_picture: bool,
    is_gone: bool,
    tries: i64,
}

impl CopiedEmojiRow {
    pub fn snowflake(&self) -> Snowflake {
        from_column(self.snowflake)
    }

    /// It was asked for so often that a picture which stands still is better than none.
    pub fn is_stubborn(&self) -> bool {
        self.tries >= STUBBORN
    }

    /// Nobody knows yet whether it has a picture.
    fn is_open(&self) -> bool {
        !self.has_picture && !self.is_gone
    }

    /// What stands for it in a text that calls it `sent`, as it can have had several names.
    pub fn written(&self, sent: &str) -> String {
        match self.has_picture {
            true => format!(":{}:", self.name),
            false => as_name(sent),
        }
    }
}

const COLUMNS: &str =
    "snowflake, name, animated, sha256 IS NOT NULL AS has_picture, is_gone, tries";

/// What became of the picture of one emoji.
#[derive(Debug)]
pub(crate) enum Fetched {
    Kept(StoredFile),
    Gone,
    Later,
}

/// Some messages that were looked at.
#[derive(Debug, Default)]
pub(crate) struct Mended {
    pub edited: Vec<DetachedForward>,
    pub reacted: Vec<(ChannelId, MessageId)>,
}

/// A copied message and what is kept beside it.
struct Looked {
    id: MessageId,
    body: Map<String, Value>,
}

impl Looked {
    /// Every emoji in it that may be of another server, those of its reactions too.
    fn emoji(&self) -> Vec<SentEmoji> {
        let of = |key: &str| self.body.get(key).unwrap_or(&Value::Null);
        let mut texts = vec![of(TEXT), of(FORWARDED_TEXT)];
        for card in of(CARD_TEXTS).as_object().into_iter().flat_map(Map::values) {
            texts.push(&card["text"]);
            texts.extend(card["fields"].as_object().into_iter().flat_map(Map::values));
        }
        let texts = texts.into_iter().filter_map(Value::as_str);
        let reacted = list(of(REACTIONS)).iter().filter_map(|reaction| {
            let emoji = &reaction["emoji"];
            Some(SentEmoji {
                id: number_of(&emoji["id"])?,
                name: emoji["name"].as_str().unwrap_or(NAMELESS).to_owned(),
                animated: emoji["animated"].as_bool().unwrap_or(false),
            })
        });
        let mut seen = HashSet::new();
        let all = texts.flat_map(emoji_in).chain(reacted);
        all.filter(|emoji| is_discords(emoji.id) && seen.insert(emoji.id))
            .collect()
    }
}

const REACTIONS: &str = "reactions";
/// One that was deleted has no name in a reaction.
const NAMELESS: &str = "emoji";

impl Store {
    /// Looks for messages from before the version that knew of these emoji. False when all were seen.
    pub(crate) async fn walk_copied_messages(&self) -> anyhow::Result<bool> {
        let mut tx = self.begin_write().await?;
        let after: Option<Uuid> =
            sqlx::query_scalar("SELECT after FROM copied_emoji_walk WHERE is_done = 0")
                .fetch_optional(&mut *tx)
                .await?;
        let Some(after) = after else {
            return Ok(false);
        };
        let last: Option<Uuid> = sqlx::query_scalar(
            "SELECT MAX(message_id) FROM (SELECT message_id FROM imported_message_extras
              WHERE message_id > ? ORDER BY message_id LIMIT ?)",
        )
        .bind(after)
        .bind(WALKED_AT_ONCE)
        .fetch_one(&mut *tx)
        .await?;
        let Some(last) = last else {
            sqlx::query("UPDATE copied_emoji_walk SET is_done = 1")
                .execute(&mut *tx)
                .await?;
            tx.commit().await?;
            return Ok(false);
        };
        sqlx::query(
            r#"INSERT INTO copied_emoji_work (message_id)
               SELECT message_id FROM imported_message_extras
                WHERE message_id > ?1 AND message_id <= ?2
                  AND (instr(body, '<:') OR instr(body, '<a:') OR instr(body, '"reactions"')
                       OR instr(body, '"sticker_items"'))
               ON CONFLICT DO NOTHING"#,
        )
        .bind(after)
        .bind(last)
        .execute(&mut *tx)
        .await?;
        sqlx::query("UPDATE copied_emoji_walk SET after = ?")
            .bind(last)
            .execute(&mut *tx)
            .await?;
        tx.commit().await?;
        Ok(true)
    }

    /// Looks at some of the messages that are waiting for it: their unknown emoji are written
    /// down, and those whose emoji were all asked for get them. `None` when there are no more.
    pub(crate) async fn mend_copied_messages(&self, limit: i64) -> anyhow::Result<Option<Mended>> {
        let open: Vec<MessageId> =
            sqlx::query_scalar("SELECT message_id FROM copied_emoji_work WHERE waits = 0 LIMIT ?")
                .bind(limit)
                .fetch_all(&self.pool)
                .await?;
        if open.is_empty() {
            return Ok(None);
        }
        let mut mended = Mended::default();
        let mut tx = self.begin_write().await?;
        let all = Whole {
            own: own_emoji(&mut tx).await?,
            is_full: sqlx::query_scalar("SELECT COUNT(*) >= ? FROM copied_emoji")
                .bind(MOST)
                .fetch_one(&mut *tx)
                .await?,
        };
        for id in open {
            let body: Option<String> =
                sqlx::query_scalar("SELECT body FROM imported_message_extras WHERE message_id = ?")
                    .bind(id)
                    .fetch_optional(&mut *tx)
                    .await?;
            let body = body.and_then(|body| serde_json::from_str(&body).ok());
            let Some(body) = body else {
                is_mended(&mut tx, id).await?;
                continue;
            };
            let message = Looked { id, body };
            mend(&mut tx, &message, &all, &mut mended).await?;
        }
        tx.commit().await?;
        Ok(Some(mended))
    }

    /// Emoji whose picture is to be asked for now.
    pub(crate) async fn wanted_copied_emoji(
        &self,
        limit: i64,
    ) -> anyhow::Result<Vec<CopiedEmojiRow>> {
        let sql = format!(
            "SELECT {COLUMNS} FROM copied_emoji
              WHERE sha256 IS NULL AND is_gone = 0 AND next_try_at <= ? ORDER BY next_try_at LIMIT ?"
        );
        let found = sqlx::query_as(sqlx::AssertSqlSafe(sql));
        let found = found.bind(now_ms()).bind(limit);
        Ok(found.fetch_all(&self.pool).await?)
    }

    /// Writes down what became of the picture of `emoji`, and has its messages looked at again
    /// where they say something else now.
    pub(crate) async fn settle_copied_emoji(
        &self,
        emoji: &CopiedEmojiRow,
        fetched: Fetched,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        let is_last = emoji.tries + 1 >= TRIES;
        let (sha256, is_gone) = match &fetched {
            Fetched::Kept(file) => (Some(file.sha256.as_slice()), false),
            Fetched::Gone => (None, true),
            Fetched::Later => (None, is_last),
        };
        if let Fetched::Kept(file) = &fetched {
            let (sha256, name) = (&file.sha256, &file.filename);
            insert_attachment(&mut tx, sha256, file.size, &file.content_type, name, None).await?;
        }
        let wait = (MINUTE_MS << emoji.tries.clamp(0, 20)).min(LONGEST_WAIT_MS);
        sqlx::query(
            "UPDATE copied_emoji SET sha256 = ?, is_gone = ?, tries = tries + 1, next_try_at = ?
              WHERE snowflake = ?",
        )
        .bind(sha256)
        .bind(is_gone)
        .bind(now_ms() + wait)
        .bind(emoji.snowflake)
        .execute(&mut *tx)
        .await?;
        if sha256.is_some() || is_gone || emoji.tries == 0 {
            sqlx::query(
                "UPDATE copied_emoji_work SET waits = 0 WHERE waits = 1 AND message_id IN
                   (SELECT message_id FROM copied_emoji_uses WHERE snowflake = ?)",
            )
            .bind(emoji.snowflake)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        Ok(())
    }

    /// Every emoji of another server that copied messages are known to have.
    pub(crate) async fn copied_emoji_rows(&self) -> anyhow::Result<Vec<CopiedEmojiRow>> {
        let sql = format!("SELECT {COLUMNS} FROM copied_emoji");
        let found = sqlx::query_as(sqlx::AssertSqlSafe(sql));
        Ok(found.fetch_all(&self.pool).await?)
    }
}

/// What holds for every message that is looked at in one step.
struct Whole {
    own: OwnEmoji,
    /// So many emoji are known that new ones are not asked for.
    is_full: bool,
}

async fn mend(
    tx: &mut Transaction<'_, Sqlite>,
    message: &Looked,
    all: &Whole,
    mended: &mut Mended,
) -> anyhow::Result<()> {
    let own = all.own.for_message(tx, message.id).await?;
    let mut foreign = message.emoji();
    foreign.retain(|emoji| !own.has(emoji.id));
    let known = known(tx, message.id, &foreign, all.is_full).await?;
    let is_new = |emoji: &CopiedEmojiRow| emoji.is_open() && emoji.tries == 0;
    if known.values().any(is_new) {
        return wait(tx, message.id).await;
    }
    let new = |emoji: &SentEmoji| {
        if let Some(late) = own.late(emoji.id) {
            return Some(late.key());
        }
        let row = known.get(&emoji.id)?;
        Some(row.written(&emoji.name))
    };
    let stickers = message.body.get(STICKERS).unwrap_or(&Value::Null);
    let line = sticker_line(stickers);
    let kept = |body: &str| with_line(body, stickers).unwrap_or_else(|| body.to_owned());
    let change = Rewrite {
        text: &|sent, shown| with_emoji(sent, shown, &new),
        kept: &kept,
        line: line.as_deref(),
    };
    let is_lost = rewrite_message(tx, message.id, &change, &mut mended.edited).await?;
    let sent = list(message.body.get(REACTIONS).unwrap_or(&Value::Null));
    if let Some(channel) = bring_reactions(tx, (message.id, sent), &own, &known).await? {
        mended.reacted.push((channel, message.id));
    }
    if !is_lost {
        own.settle(tx, message.id).await?;
    }
    // One that could not be fetched yet is written by its name until it is.
    if known.values().any(CopiedEmojiRow::is_open) {
        return wait(tx, message.id).await;
    }
    is_mended(tx, message.id).await
}

async fn is_mended(tx: &mut Transaction<'_, Sqlite>, message: MessageId) -> anyhow::Result<()> {
    sqlx::query("DELETE FROM copied_emoji_work WHERE message_id = ?")
        .bind(message)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

async fn wait(tx: &mut Transaction<'_, Sqlite>, message: MessageId) -> anyhow::Result<()> {
    sqlx::query("UPDATE copied_emoji_work SET waits = 1 WHERE message_id = ?")
        .bind(message)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

/// The text as Discord sent it gets the line of the stickers as well, or it would not be found in
/// what is shown any more. `None` when there is nothing to add.
fn with_line(body: &str, stickers: &Value) -> Option<String> {
    let line = sticker_line(stickers)?;
    let mut body: Map<String, Value> = serde_json::from_str(body).ok()?;
    let sent = body.get(TEXT)?.as_str()?;
    if sent.ends_with(&line) {
        return None;
    }
    let sent = with_sticker_line(sent.to_owned(), stickers);
    body.insert(TEXT.to_owned(), json!(sent));
    Some(Value::Object(body).to_string())
}

/// Writes down which emoji stand in `message`, and says what is known of them.
async fn known(
    tx: &mut Transaction<'_, Sqlite>,
    message: MessageId,
    emoji: &[SentEmoji],
    is_full: bool,
) -> anyhow::Result<HashMap<Snowflake, CopiedEmojiRow>> {
    let mut known = HashMap::new();
    for emoji in emoji {
        let id = EmojiId::generate();
        let sent_name: String = emoji.name.chars().take(LONGEST_NAME).collect();
        let sql = format!(
            "INSERT INTO copied_emoji (snowflake, id, name, sent_name, animated, is_gone)
             VALUES (?, ?, ?, ?, ?, ?)
             ON CONFLICT (snowflake) DO UPDATE SET animated = MAX(animated, excluded.animated),
               sent_name = CASE sent_name WHEN '{NAMELESS}' THEN excluded.sent_name ELSE sent_name END
             RETURNING {COLUMNS}"
        );
        let row: CopiedEmojiRow = sqlx::query_as(sqlx::AssertSqlSafe(sql))
            .bind(to_column(emoji.id))
            .bind(id)
            .bind(native_name(id, &emoji.name))
            .bind(sent_name)
            .bind(emoji.animated)
            .bind(is_full)
            .fetch_one(&mut **tx)
            .await?;
        sqlx::query(
            "INSERT INTO copied_emoji_uses (snowflake, message_id) VALUES (?, ?) ON CONFLICT DO NOTHING",
        )
        .bind(row.snowflake)
        .bind(message)
        .execute(&mut **tx)
        .await?;
        known.insert(emoji.id, row);
    }
    Ok(known)
}

/// Discord's names have at most 32; text that somebody typed can have any.
const LONGEST_NAME: usize = 32;
