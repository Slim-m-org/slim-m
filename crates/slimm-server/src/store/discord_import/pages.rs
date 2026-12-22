// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One page of history in one transaction, together with the place the walk goes on from.

use std::collections::HashMap;

use slimm_discord::ids::{Kind, Snowflake};
use slimm_discord::inbound::Poll;
use slimm_discord::inbound_cards::Card;
use sqlx::{QueryBuilder, Row, SqliteConnection};
use uuid::Uuid;

use super::counts::{Uneven, write_uneven};
use super::jobs::{Note, write_notes};
use super::people::save_person;
use super::{PersonRow, SEQ_STEP, to_column};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::store::{Store, now_ms};

/// A file that is fetched after its message is in place.
#[derive(Debug, Clone)]
pub(crate) struct WantedFile {
    pub snowflake: Snowflake,
    pub address: String,
    pub filename: String,
    pub size: i64,
    pub spoiler: bool,
    pub voice: Option<(i64, Vec<u8>)>,
}

#[derive(Debug, Clone)]
pub(crate) struct WantedForward {
    pub message: Snowflake,
    pub channel: Snowflake,
    pub content: String,
    pub written_ms: i64,
}

/// A message in slim-m's terms, ready to be written.
#[derive(Debug, Clone, Default)]
pub(crate) struct PlacedMessage {
    pub id: Uuid,
    pub snowflake: Snowflake,
    pub author: Option<Snowflake>,
    /// A webhook's name on this one message.
    pub shown_as: Option<String>,
    pub content: String,
    pub created_at: i64,
    pub edited_at: Option<i64>,
    pub reply_to: Option<Snowflake>,
    pub thread: Option<Snowflake>,
    pub files: Vec<WantedFile>,
    pub cards: Vec<Card>,
    pub components: Option<String>,
    pub reactions: Vec<(String, i64)>,
    pub poll: Option<Poll>,
    pub forward: Option<WantedForward>,
    pub without_previews: bool,
    pub extras: Option<String>,
}

pub(crate) struct Page<'a> {
    pub import: Uuid,
    pub key: &'a [u8; 32],
    pub channel: Snowflake,
    pub channel_id: ChannelId,
    /// Newest first, as Discord sends them.
    pub messages: &'a [PlacedMessage],
    /// Everybody in it that is not known yet.
    pub people: &'a [PersonRow],
    /// What the next page is older than; the same as before when this is the last.
    pub before: Option<Snowflake>,
    pub notes: &'a [Note],
    /// Messages of the page that were not placed, and why.
    pub uneven: &'a [(Snowflake, Uneven)],
}

#[derive(Debug, Default)]
pub(crate) struct Written {
    pub people: Vec<(Snowflake, UserId)>,
}

/// What a batch of inserts needs to know about where it goes.
pub(super) struct Target<'a> {
    pub key: &'a [u8; 32],
    pub channel: Snowflake,
    pub channel_id: ChannelId,
}

impl Store {
    /// All of a page or nothing of it, so a stop at any moment neither loses nor doubles a message.
    pub(crate) async fn write_discord_page(
        &self,
        page: &Page<'_>,
        authors: &HashMap<Snowflake, UserId>,
    ) -> anyhow::Result<Written> {
        let names_shown = self.imported_names_shown().await?;
        let mut tx = self.begin_write().await?;
        let mut people = Vec::with_capacity(page.people.len());
        for person in page.people {
            let user = save_person(&mut tx, page.key, person, names_shown).await?;
            people.push((Snowflake(person.snowflake), user));
        }
        let next: i64 =
            sqlx::query_scalar("SELECT next_seq FROM discord_channels WHERE snowflake = ?")
                .bind(to_column(page.channel))
                .fetch_one(&mut *tx)
                .await?;
        let fresh: HashMap<_, _> = people.iter().copied().collect();
        let author = |id: &Snowflake| fresh.get(id).or_else(|| authors.get(id)).copied();
        let placed: Vec<_> = page
            .messages
            .iter()
            .enumerate()
            .rev()
            .map(|(n, m)| {
                (
                    next - n as i64 * SEQ_STEP,
                    m,
                    m.author.as_ref().and_then(author),
                )
            })
            .collect();
        let target = Target {
            key: page.key,
            channel: page.channel,
            channel_id: page.channel_id,
        };
        let added = insert_messages(&mut tx, &target, &placed).await?;
        sqlx::query(
            "UPDATE discord_channels SET before = COALESCE(?, before), next_seq = ?, copied = copied + ?,
                    state = 'reading' WHERE snowflake = ?",
        )
        .bind(page.before.map(to_column))
        .bind(next - page.messages.len() as i64 * SEQ_STEP)
        .bind(added as i64)
        .bind(to_column(page.channel))
        .execute(&mut *tx)
        .await?;
        write_uneven(&mut tx, page.key, page.channel, page.uneven).await?;
        write_notes(&mut tx, page.import, page.notes).await?;
        tx.commit().await?;
        Ok(Written { people })
    }
}

/// Oldest first, so that a reply finds its original when both are in one batch.
pub(super) async fn insert_messages(
    conn: &mut SqliteConnection,
    target: &Target<'_>,
    placed: &[(i64, &PlacedMessage, Option<UserId>)],
) -> anyhow::Result<usize> {
    if placed.is_empty() {
        return Ok(0);
    }
    let mut query = QueryBuilder::new(
        "INSERT INTO messages (id, channel_id, author_id, seq, content, created_at, edited_at) ",
    );
    query.push_values(placed, |mut row, (seq, message, author)| {
        row.push_bind(message.id)
            .push_bind(target.channel_id)
            .push_bind(*author)
            .push_bind(*seq)
            .push_bind(&message.content)
            .push_bind(message.created_at)
            .push_bind(message.edited_at);
    });
    query.push(" ON CONFLICT DO NOTHING RETURNING id");
    let rows = query.build().fetch_all(&mut *conn).await?;
    let added: std::collections::HashSet<Uuid> = rows
        .iter()
        .map(|row| row.try_get("id"))
        .collect::<Result<_, _>>()?;
    let kept = || {
        placed
            .iter()
            .map(|(_, message, _)| *message)
            .filter(|m| added.contains(&m.id))
    };
    for message in kept() {
        insert_parts(conn, target, message).await?;
    }
    link_replies(conn, target.key, kept()).await?;
    Ok(added.len())
}

async fn insert_parts(
    conn: &mut SqliteConnection,
    target: &Target<'_>,
    message: &PlacedMessage,
) -> anyhow::Result<()> {
    let id = message.id;
    if let Some(name) = &message.shown_as {
        two(
            conn,
            "INSERT INTO webhook_message_usernames (message_id, username) VALUES (?, ?)",
            id,
            name,
        )
        .await?;
    }
    if let Some(rows) = &message.components {
        two(
            conn,
            "INSERT INTO message_components (message_id, components) VALUES (?, ?)",
            id,
            rows,
        )
        .await?;
    }
    if let Some(extras) = &message.extras {
        two(
            conn,
            "INSERT INTO imported_message_extras (message_id, body) VALUES (?, ?)",
            id,
            extras,
        )
        .await?;
    }
    if message.without_previews {
        sqlx::query("INSERT INTO message_link_preview_suppressions (message_id, suppressed_at) VALUES (?, ?)")
            .bind(id)
            .bind(message.created_at)
            .execute(&mut *conn)
            .await?;
    }
    for (position, (emoji, count)) in message.reactions.iter().enumerate() {
        sqlx::query(
            "INSERT INTO imported_reactions (message_id, emoji, count, position) VALUES (?, ?, ?, ?)
             ON CONFLICT DO UPDATE SET count = count + excluded.count",
        )
        .bind(id)
        .bind(emoji)
        .bind(count)
        .bind(position as i64)
        .execute(&mut *conn)
        .await?;
    }
    for (position, card) in message.cards.iter().enumerate() {
        insert_card(conn, id, position as i64, card).await?;
    }
    if let Some(poll) = &message.poll {
        insert_poll(conn, target.channel_id, message, poll).await?;
    }
    if let Some(forward) = &message.forward {
        sqlx::query(
            "INSERT INTO message_forwards (message_id, origin_message_id, origin_channel_id, origin_created_at, origin_content)
             VALUES (?, ?, ?, ?, ?)",
        )
        .bind(id)
        .bind(forward.message.imported_uuid(Kind::Message, target.key))
        .bind(forward.channel.imported_uuid(Kind::Channel, target.key))
        .bind(forward.written_ms)
        .bind(&forward.content)
        .execute(&mut *conn)
        .await?;
    }
    for (position, file) in message.files.iter().enumerate() {
        sqlx::query(
            "INSERT INTO discord_import_files
                 (message_id, channel, position, snowflake, address, filename, size, spoiler, duration_ms, waveform)
             VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING",
        )
        .bind(id)
        .bind(to_column(target.channel))
        .bind(position as i64)
        .bind(to_column(file.snowflake))
        .bind(&file.address)
        .bind(&file.filename)
        .bind(file.size)
        .bind(file.spoiler)
        .bind(file.voice.as_ref().map(|v| v.0))
        .bind(file.voice.as_ref().map(|v| v.1.as_slice()))
        .execute(&mut *conn)
        .await?;
    }
    if let Some(thread) = message.thread {
        attach_thread(conn, thread, id).await?;
    }
    Ok(())
}

async fn two(
    conn: &mut SqliteConnection,
    sql: &'static str,
    id: Uuid,
    text: &str,
) -> anyhow::Result<()> {
    sqlx::query(sql).bind(id).bind(text).execute(conn).await?;
    Ok(())
}

async fn insert_card(
    conn: &mut SqliteConnection,
    id: Uuid,
    position: i64,
    card: &Card,
) -> anyhow::Result<()> {
    sqlx::query(
        "INSERT INTO message_embeds (message_id, position, title, description, url, color, author_name,
                                     author_url, footer_text, embed_timestamp, image_url, thumbnail_url)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
    )
    .bind(id)
    .bind(position)
    .bind(&card.title)
    .bind(&card.description)
    .bind(&card.url)
    .bind(card.color)
    .bind(&card.author_name)
    .bind(&card.author_url)
    .bind(&card.footer)
    .bind(card.timestamp_ms)
    .bind(&card.image)
    .bind(&card.thumbnail)
    .execute(&mut *conn)
    .await?;
    for (index, field) in card.fields.iter().enumerate() {
        sqlx::query(
            "INSERT INTO message_embed_fields (message_id, position, field_index, name, value, inline)
             VALUES (?, ?, ?, ?, ?, ?)",
        )
        .bind(id)
        .bind(position)
        .bind(index as i64)
        .bind(&field.name)
        .bind(&field.value)
        .bind(field.inline)
        .execute(&mut *conn)
        .await?;
    }
    Ok(())
}

async fn insert_poll(
    conn: &mut SqliteConnection,
    channel: ChannelId,
    message: &PlacedMessage,
    poll: &Poll,
) -> anyhow::Result<()> {
    sqlx::query("INSERT INTO polls (message_id, channel_id, question, close_at, created_at) VALUES (?, ?, ?, ?, ?)")
        .bind(message.id)
        .bind(channel)
        .bind(&poll.question)
        .bind(poll.closes_ms)
        .bind(message.created_at)
        .execute(&mut *conn)
        .await?;
    for (position, (label, votes)) in poll.options.iter().enumerate() {
        sqlx::query("INSERT INTO poll_options (message_id, position, label) VALUES (?, ?, ?)")
            .bind(message.id)
            .bind(position as i64)
            .bind(label)
            .execute(&mut *conn)
            .await?;
        if *votes > 0 {
            sqlx::query(
                "INSERT INTO imported_poll_votes (message_id, position, count) VALUES (?, ?, ?)",
            )
            .bind(message.id)
            .bind(position as i64)
            .bind(votes)
            .execute(&mut *conn)
            .await?;
        }
    }
    Ok(())
}

/// Hangs a thread off its message and brings it into sight; a private one has no message.
async fn attach_thread(
    conn: &mut SqliteConnection,
    thread: Snowflake,
    message: Uuid,
) -> anyhow::Result<bool> {
    let done = sqlx::query(
        "UPDATE channels SET parent_message_id = ?, deleted_at = NULL
          WHERE parent_message_id IS NULL
            AND id = (SELECT channel_id FROM discord_channels WHERE snowflake = ? AND kind IN (10, 11))",
    )
    .bind(message)
    .bind(to_column(thread))
    .execute(conn)
    .await?;
    Ok(done.rows_affected() == 1)
}

/// History comes newest first, so most replies wait here for the original to arrive.
async fn link_replies<'a>(
    conn: &mut SqliteConnection,
    key: &[u8; 32],
    added: impl Iterator<Item = &'a PlacedMessage> + Clone,
) -> anyhow::Result<()> {
    for message in added.clone() {
        let Some(parent) = message.reply_to else {
            continue;
        };
        let done = sqlx::query(
            "UPDATE messages SET reply_to_id = ?1 WHERE id = ?2 AND EXISTS (SELECT 1 FROM messages WHERE id = ?1)",
        )
        .bind(parent.imported_uuid(Kind::Message, key))
        .bind(message.id)
        .execute(&mut *conn)
        .await?;
        if done.rows_affected() == 0 {
            sqlx::query("INSERT INTO discord_import_replies (parent, child) VALUES (?, ?) ON CONFLICT DO NOTHING")
                .bind(to_column(parent))
                .bind(message.id)
                .execute(&mut *conn)
                .await?;
        }
    }
    let mut query = QueryBuilder::new("DELETE FROM discord_import_replies WHERE parent IN (");
    let mut ids = query.separated(", ");
    for message in added {
        ids.push_bind(to_column(message.snowflake));
    }
    query.push(") RETURNING parent, child");
    for row in query.build().fetch_all(&mut *conn).await? {
        let parent = super::from_column(row.try_get("parent")?);
        sqlx::query("UPDATE messages SET reply_to_id = ? WHERE id = ?")
            .bind(parent.imported_uuid(Kind::Message, key))
            .bind(row.try_get::<Uuid, _>("child")?)
            .execute(&mut *conn)
            .await?;
    }
    Ok(())
}

impl Store {
    /// Pins of one channel; those of messages that were not copied are left out.
    pub(crate) async fn pin_discord_messages(
        &self,
        channel: ChannelId,
        pins: &[(MessageId, i64)],
    ) -> anyhow::Result<usize> {
        let mut tx = self.begin_write().await?;
        let mut added = 0;
        for (message, at) in pins {
            let done = sqlx::query(
                "INSERT INTO pinned_messages (channel_id, message_id, pinned_at)
                 SELECT channel_id, id, ? FROM messages WHERE id = ? AND channel_id = ? AND deleted_at IS NULL
                 ON CONFLICT DO NOTHING",
            )
            .bind(at)
            .bind(message)
            .bind(channel)
            .execute(&mut *tx)
            .await?;
            added += done.rows_affected() as usize;
        }
        tx.commit().await?;
        Ok(added)
    }

    /// Replies whose original was deleted on Discord: the number stays with the message.
    pub(crate) async fn settle_discord_replies(&self) -> anyhow::Result<i64> {
        let mut all = 0;
        loop {
            let mut tx = self.begin_write().await?;
            sqlx::query(
                "INSERT INTO imported_message_extras (message_id, body)
                 SELECT child, json_object('reply_to', CAST(parent AS TEXT))
                   FROM (SELECT child, parent FROM discord_import_replies ORDER BY child LIMIT 500) WHERE true
                 ON CONFLICT DO UPDATE SET body = json_patch(body, excluded.body)",
            )
            .execute(&mut *tx)
            .await?;
            let settled = sqlx::query(
                "DELETE FROM discord_import_replies WHERE child IN
                   (SELECT child FROM discord_import_replies ORDER BY child LIMIT 500)",
            )
            .execute(&mut *tx)
            .await?
            .rows_affected();
            tx.commit().await?;
            all += settled as i64;
            if settled < 500 {
                return Ok(all);
            }
        }
    }
}

/// When a message was written, from its number alone.
pub(crate) fn written_at(id: Snowflake) -> i64 {
    i64::try_from(id.unix_ms()).unwrap_or_else(|_| now_ms())
}
