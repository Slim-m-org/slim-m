// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What changed about a message on Discord after it was copied.

use std::borrow::Cow;
use std::collections::HashMap;

use serde_json::{Map, Value};
use slimm_discord::ids::Snowflake;
use slimm_discord::text::without_file_link;
use sqlx::{QueryBuilder, SqliteConnection, SqliteExecutor};
use uuid::Uuid;

use super::blocks::LeftOut;
use super::links::take_out_what_came;
use super::lost::keep_lost;
use super::pages::PlacedMessage;
use super::parts::{insert_cards, insert_files, insert_reactions, insert_texts, insert_votes};
use super::{SAID_AT, from_column, to_column};
use crate::ids::{ChannelId, MessageId};
use crate::store::{Store, now_ms};

/// Counts by message, each with what is counted, in the order they are shown.
type Counted<T> = HashMap<Uuid, Vec<(T, i64)>>;

/// Beside a reply whose original is not on Discord any more.
const REPLY_TO: &str = "reply_to";
/// What is kept beside a message and holds counts, such as those of super reactions.
const COUNTED: [&str; 2] = ["reactions", "poll"];

impl Store {
    /// An edit made on Discord: the text, the cards, the buttons and the files as they are now.
    pub(crate) async fn edit_discord_message(
        &self,
        channel: Snowflake,
        message: &PlacedMessage,
    ) -> anyhow::Result<()> {
        let key = self.discord_key().await?;
        let mut tx = self.begin_write().await?;
        let left_out = LeftOut::read(&mut tx, &key).await?;
        let mut message = left_out.out_of_message(message)?.into_owned();
        let is_other_files = has_other_files(&mut tx, &message).await?;
        let kept: Option<String> =
            sqlx::query_scalar("SELECT body FROM imported_message_extras WHERE message_id = ?")
                .bind(message.id)
                .fetch_optional(&mut *tx)
                .await?;
        if !is_other_files {
            take_out_what_came(&mut tx, &mut message).await?;
            keep_lost(&mut message, kept.as_deref())?;
        }
        let here: Option<ChannelId> = sqlx::query_scalar(
            "UPDATE messages SET content = ?, edited_at = ? WHERE id = ? AND deleted_at IS NULL RETURNING channel_id",
        )
        .bind(&message.content)
        .bind(message.edited_at)
        .bind(message.id)
        .fetch_optional(&mut *tx)
        .await?;
        let Some(here) = here else {
            return Ok(());
        };
        for sql in [
            "DELETE FROM message_embed_fields WHERE message_id = ?",
            "DELETE FROM message_embeds WHERE message_id = ?",
            "DELETE FROM message_components WHERE message_id = ?",
            "DELETE FROM imported_message_extras WHERE message_id = ?",
            "DELETE FROM webhook_message_usernames WHERE message_id = ?",
            "DELETE FROM webhook_message_pictures WHERE message_id = ?",
            "DELETE FROM message_link_preview_suppressions WHERE message_id = ?",
        ] {
            sqlx::query(sql).bind(message.id).execute(&mut *tx).await?;
        }
        message.extras = with_own_notes(message.extras.take(), kept)?;
        insert_texts(&mut tx, &[&message]).await?;
        insert_cards(&mut tx, &[&message]).await?;
        if is_other_files {
            for sql in [
                "DELETE FROM message_attachments WHERE message_id = ?",
                "DELETE FROM discord_import_files WHERE message_id = ?",
            ] {
                sqlx::query(sql).bind(message.id).execute(&mut *tx).await?;
            }
            insert_files(&mut tx, to_column(channel), &[&message]).await?;
        }
        crate::store::message_ops::insert_message_op(
            &mut tx,
            here,
            MessageId(message.id),
            "edit",
            None,
            now_ms(),
        )
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Brings reactions and votes up to date, which change without an edit. How many
    /// messages had other ones.
    pub(crate) async fn recount_discord_messages(
        &self,
        messages: &[PlacedMessage],
    ) -> anyhow::Result<usize> {
        if messages.is_empty() {
            return Ok(0);
        }
        let ids = serde_json::to_string(&messages.iter().map(|m| hex(m.id)).collect::<Vec<_>>())?;
        let reactions: Vec<(Uuid, String, i64)> = sqlx::query_as(
            "SELECT message_id, emoji, count FROM imported_reactions
              WHERE message_id IN (SELECT unhex(value) FROM json_each(?)) ORDER BY message_id, position",
        )
        .bind(&ids)
        .fetch_all(&self.pool)
        .await?;
        let votes: Vec<(Uuid, i64, i64)> = sqlx::query_as(
            "SELECT message_id, position, count FROM imported_poll_votes
              WHERE message_id IN (SELECT unhex(value) FROM json_each(?)) ORDER BY message_id, position",
        )
        .bind(&ids)
        .fetch_all(&self.pool)
        .await?;
        let (mut reactions, mut votes) = (by_message(reactions), by_message(votes));
        let names = names_here(&self.pool, messages).await?;
        let mut changed = 0;
        for read in messages {
            let message = with_names(read, &names);
            let reacted = reactions.remove(&message.id).unwrap_or_default();
            let voted = votes.remove(&message.id).unwrap_or_default();
            let is_reacted = reacted != reactions_of(&message);
            let is_voted = voted != votes_of(&message);
            if !is_reacted && !is_voted {
                continue;
            }
            let mut tx = self.begin_write().await?;
            // Some may have got theirs since.
            let names = names_here(&mut *tx, std::slice::from_ref(read)).await?;
            let message = with_names(read, &names);
            if is_reacted {
                sqlx::query("DELETE FROM imported_reactions WHERE message_id = ?")
                    .bind(message.id)
                    .execute(&mut *tx)
                    .await?;
                insert_reactions(&mut tx, &[&message]).await?;
            }
            if is_voted {
                sqlx::query("DELETE FROM imported_poll_votes WHERE message_id = ?")
                    .bind(message.id)
                    .execute(&mut *tx)
                    .await?;
                insert_votes(&mut tx, &[&message]).await?;
            }
            replace_counted(&mut tx, &message).await?;
            tx.commit().await?;
            changed += 1;
        }
        Ok(changed)
    }

    /// A channel is read a second time from here on.
    pub(crate) async fn begin_reading_again(&self, channel: Snowflake) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_channels SET again = 0 WHERE snowflake = ? AND again != 0")
            .bind(to_column(channel))
            .execute(&self.writer)
            .await?;
        Ok(())
    }

    pub(crate) async fn was_read_again(
        &self,
        channel: Snowflake,
        messages: i64,
    ) -> anyhow::Result<()> {
        sqlx::query("UPDATE discord_channels SET again = again + ? WHERE snowflake = ?")
            .bind(messages)
            .bind(to_column(channel))
            .execute(&self.writer)
            .await?;
        Ok(())
    }
}

/// A message that Discord sent anew as a copy would write it: without whoever asked to be left
/// out, without the links to files that are here, and with the note of what could not be brought.
pub(in crate::store) async fn as_written_here(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    message: &PlacedMessage,
) -> anyhow::Result<PlacedMessage> {
    let left_out = LeftOut::read(conn, key).await?;
    let mut message = left_out.out_of_message(message)?.into_owned();
    let links: Vec<Snowflake> = message
        .files
        .iter()
        .filter(|f| f.is_link)
        .map(|f| f.snowflake)
        .collect();
    for link in links {
        let is_here: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM copied_files k
                 JOIN message_attachments m ON m.sha256 = k.sha256
                WHERE k.snowflake = ? AND m.message_id = ?)",
        )
        .bind(to_column(link))
        .bind(message.id)
        .fetch_one(&mut *conn)
        .await?;
        if let Some(rest) = without_file_link(&message.content, link).filter(|_| is_here) {
            message.content = rest;
        }
    }
    let kept: Option<String> =
        sqlx::query_scalar("SELECT body FROM imported_message_extras WHERE message_id = ?")
            .bind(message.id)
            .fetch_optional(&mut *conn)
            .await?;
    keep_lost(&mut message, kept.as_deref())?;
    Ok(message)
}

/// The names that emoji without one in `messages` have by now: `discord::import::emoji` gives them
/// at any time, also while a copy runs that does not know of it.
async fn names_here(
    db: impl SqliteExecutor<'_>,
    messages: &[PlacedMessage],
) -> anyhow::Result<HashMap<Snowflake, String>> {
    let nameless = messages.iter().flat_map(|m| &m.nameless);
    let nameless: Vec<i64> = nameless.map(|one| to_column(one.emoji)).collect();
    if nameless.is_empty() {
        return Ok(HashMap::new());
    }
    let named: Vec<(i64, String)> = sqlx::query_as(
        "SELECT snowflake, name FROM copied_emoji
          WHERE snowflake IN (SELECT value FROM json_each(?))",
    )
    .bind(serde_json::to_string(&nameless)?)
    .fetch_all(db)
    .await?;
    let named = named.into_iter();
    Ok(named.map(|(id, name)| (from_column(id), name)).collect())
}

fn with_names<'a>(
    message: &'a PlacedMessage,
    names: &HashMap<Snowflake, String>,
) -> Cow<'a, PlacedMessage> {
    let mut named = Cow::Borrowed(message);
    // From the last one on, so that the places of the others stay right.
    for one in message.nameless.iter().rev() {
        if let Some(name) = names.get(&one.emoji) {
            let reaction = (format!(":{name}:"), one.count);
            named.to_mut().reactions.insert(one.before, reaction);
        }
    }
    named
}

fn hex(id: Uuid) -> String {
    id.simple().to_string()
}

fn by_message<T>(rows: Vec<(Uuid, T, i64)>) -> Counted<T> {
    let mut all = Counted::new();
    for (message, what, count) in rows {
        all.entry(message).or_default().push((what, count));
    }
    all
}

/// As they are stored: two kinds that are one emoji here are counted together.
fn reactions_of(message: &PlacedMessage) -> Vec<(String, i64)> {
    let mut all: Vec<(String, i64)> = Vec::new();
    for (emoji, count) in &message.reactions {
        match all.iter_mut().find(|(known, _)| known == emoji) {
            Some((_, sum)) => *sum += count,
            None => all.push((emoji.clone(), *count)),
        }
    }
    all
}

fn votes_of(message: &PlacedMessage) -> Vec<(i64, i64)> {
    let options = message.poll.iter().flat_map(|poll| poll.options.iter());
    options
        .enumerate()
        .filter(|(_, (_, votes))| *votes > 0)
        .map(|(position, (_, votes))| (position as i64, *votes))
        .collect()
}

/// What the copy itself wrote beside a message stays when the rest is replaced.
fn with_own_notes(new: Option<String>, old: Option<String>) -> anyhow::Result<Option<String>> {
    let (mut body, old) = (fields(&new)?, fields(&old)?);
    for own in [SAID_AT, REPLY_TO] {
        if let Some(note) = old.get(own) {
            body.entry(own).or_insert_with(|| note.clone());
        }
    }
    Ok((!body.is_empty()).then(|| Value::Object(body).to_string()))
}

/// The counts kept beside a message, as Discord gives them now.
async fn replace_counted(
    conn: &mut SqliteConnection,
    message: &PlacedMessage,
) -> anyhow::Result<()> {
    let here = "SELECT body FROM imported_message_extras WHERE message_id = ?";
    let here = sqlx::query_scalar(here).bind(message.id);
    let old: Option<String> = here.fetch_optional(&mut *conn).await?;
    let mut body = fields(&old)?;
    let mut new = fields(&message.extras)?;
    for counted in COUNTED {
        match new.remove(counted) {
            Some(now) => body.insert(counted.to_owned(), now),
            None => body.remove(counted),
        };
    }
    let sql = match body.is_empty() {
        true => "DELETE FROM imported_message_extras WHERE message_id = ?1 AND ?2 IS NOT NULL",
        false => {
            "INSERT INTO imported_message_extras (message_id, body) VALUES (?1, ?2)
             ON CONFLICT DO UPDATE SET body = excluded.body"
        }
    };
    sqlx::query(sql)
        .bind(message.id)
        .bind(Value::Object(body).to_string())
        .execute(conn)
        .await?;
    Ok(())
}

fn fields(extras: &Option<String>) -> anyhow::Result<Map<String, Value>> {
    let read = extras.as_deref().map(serde_json::from_str).transpose()?;
    Ok(read.unwrap_or_default())
}

/// Whether the files of a message are others than those that are here or on their way.
async fn has_other_files(
    conn: &mut SqliteConnection,
    message: &PlacedMessage,
) -> anyhow::Result<bool> {
    let mut query =
        QueryBuilder::new("SELECT filename FROM message_attachments WHERE message_id = ");
    query.push_bind(message.id);
    query.push(" UNION ALL SELECT filename FROM discord_import_files WHERE message_id = ");
    query.push_bind(message.id);
    let mut here: Vec<String> = query.build_query_scalar().fetch_all(conn).await?;
    let mut there: Vec<String> = message.files.iter().map(|f| f.filename.clone()).collect();
    here.sort_unstable();
    there.sort_unstable();
    Ok(here != there)
}
