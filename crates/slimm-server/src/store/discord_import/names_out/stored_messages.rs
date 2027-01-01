// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Writes other words into one stored message: its text, cards and forward, the forwards made of
//! it, and the copies that reports hold.

use serde_json::{Map, Value};
use slimm_discord::inbound_cards::{Card, Field};
use sqlx::{Sqlite, SqliteConnection, Transaction};

use super::super::lost::split_lost;
use super::super::mentions::Found;
use super::super::pages::PlacedMessage;
use super::super::parts::insert_cards;
use super::Texts;
use crate::ids::{ChannelId, MessageId};
use crate::store::message_ops::insert_message_op;
use crate::store::report_copy::report_copy;
use crate::store::{DetachedForward, now_ms};

/// What is to change in a message.
pub(in super::super) struct Rewrite<'a> {
    /// The new form of a text, by how Discord sent it and what it is now.
    pub text: &'a (dyn Fn(&str, &str) -> Found + Sync),
    /// What stays beside the message from now on, by what was kept.
    pub kept: &'a (dyn Fn(&str) -> String + Sync),
    /// The message ends with this, unless somebody here wrote it anew.
    pub line: Option<&'a str>,
}

/// What a report of `id` would keep now, when one was filed at all.
async fn reported_copy(
    conn: &mut SqliteConnection,
    id: MessageId,
) -> anyhow::Result<Option<String>> {
    let content: Option<String> = sqlx::query_scalar(
        "SELECT content FROM messages WHERE id = ?1 AND EXISTS
           (SELECT 1 FROM reports WHERE subject_kind = 'message' AND subject_id = ?1)",
    )
    .bind(id)
    .fetch_optional(&mut *conn)
    .await?;
    Ok(match content {
        Some(content) => Some(report_copy(conn, id, content).await?),
        None => None,
    })
}

/// Gives every report that still holds `before`, the copy of `id` from before it changed, the new one.
async fn renew_report_copy(
    conn: &mut SqliteConnection,
    id: MessageId,
    before: Option<String>,
) -> anyhow::Result<()> {
    let Some(before) = before else {
        return Ok(());
    };
    let Some(after) = reported_copy(conn, id).await? else {
        return Ok(());
    };
    sqlx::query(
        "UPDATE reports SET snapshot = ? WHERE subject_kind = 'message' AND subject_id = ? AND snapshot = ?",
    )
    .bind(after)
    .bind(id)
    .bind(before)
    .execute(&mut *conn)
    .await?;
    Ok(())
}

/// True when a text is not what was made of the one Discord sent, so that it stays as it is.
pub(in super::super) async fn rewrite_message(
    tx: &mut Transaction<'_, Sqlite>,
    id: MessageId,
    change: &Rewrite<'_>,
    edited: &mut Vec<DetachedForward>,
) -> anyhow::Result<bool> {
    let before = reported_copy(tx, id).await?;
    let is_lost = rewrite_texts(tx, id, change, edited).await?;
    renew_report_copy(tx, id, before).await?;
    Ok(is_lost)
}

/// [`rewrite_message`] for its text, its cards and what it forwards.
async fn rewrite_texts(
    tx: &mut Transaction<'_, Sqlite>,
    id: MessageId,
    change: &Rewrite<'_>,
    edited: &mut Vec<DetachedForward>,
) -> anyhow::Result<bool> {
    let row: Option<(ChannelId, String, String, bool)> = sqlx::query_as(
        "SELECT m.channel_id, m.content, e.body,
                EXISTS (SELECT 1 FROM message_edits WHERE message_id = m.id)
           FROM imported_message_extras e JOIN messages m ON m.id = e.message_id WHERE m.id = ?",
    )
    .bind(id)
    .fetch_optional(&mut **tx)
    .await?;
    let Some((channel, content, body, is_edited_here)) = row else {
        return Ok(false);
    };
    let forward: Option<Origin> = sqlx::query_as(
        "SELECT origin_message_id, origin_channel_id, origin_created_at, origin_content
           FROM message_forwards WHERE message_id = ?",
    )
    .bind(id)
    .fetch_optional(&mut **tx)
    .await?;
    let kept: Map<String, Value> = serde_json::from_str(&body)?;
    // The note about lost files is no part of what was sent, which the text is compared with.
    let (words, note) = split_lost(&content, &kept);
    let mut texts = Texts {
        // Whoever edited it here wrote every word of it.
        content: if is_edited_here {
            String::new()
        } else {
            words.to_owned()
        },
        cards: cards_of(tx, id).await?,
        forwarded: forward.as_ref().map(|origin| origin.3.clone()),
    };
    let mut changed = texts.rewrite(&kept, change.text);
    if let Some(line) = change.line.filter(|_| !is_edited_here)
        && !texts.content.ends_with(line)
    {
        let gap = if texts.content.is_empty() { "" } else { "\n" };
        texts.content.push_str(&format!("{gap}{line}"));
        changed.content = true;
    }
    if changed.content {
        if !note.is_empty() && !note.starts_with('\n') && !texts.content.is_empty() {
            texts.content.push('\n');
        }
        texts.content.push_str(note);
    }
    sqlx::query(
        "UPDATE imported_message_extras SET body = ?1 WHERE message_id = ?2 AND body != ?1",
    )
    .bind((change.kept)(&body))
    .bind(id)
    .execute(&mut **tx)
    .await?;
    let now = now_ms();
    if changed.content {
        sqlx::query("UPDATE messages SET content = ? WHERE id = ?")
            .bind(&texts.content)
            .bind(id)
            .execute(&mut **tx)
            .await?;
        sqlx::query(
            "UPDATE reports SET snapshot = ? WHERE subject_kind = 'message' AND subject_id = ? AND snapshot = ?",
        )
        .bind(&texts.content)
        .bind(id)
        .bind(&content)
        .execute(&mut **tx)
        .await?;
        // Forwards made here say what it said until now.
        let copies: Vec<(MessageId, ChannelId)> = sqlx::query_as(
            "SELECT f.message_id, m.channel_id FROM message_forwards f JOIN messages m ON m.id = f.message_id
              WHERE f.origin_message_id = ? AND f.origin_content = ? AND f.origin_removed_at IS NULL",
        )
        .bind(id)
        .bind(&content)
        .fetch_all(&mut **tx)
        .await?;
        for (copy, at) in copies {
            edited.push(change_forward(tx, (copy, at), &texts.content, now).await?);
        }
    }
    if changed.cards {
        // Replaced and not updated: the search follows only what comes and goes.
        for sql in [
            "DELETE FROM message_embed_fields WHERE message_id = ?",
            "DELETE FROM message_embeds WHERE message_id = ?",
        ] {
            sqlx::query(sql).bind(id).execute(&mut **tx).await?;
        }
        let cards = PlacedMessage {
            id: id.0,
            cards: texts.cards,
            ..PlacedMessage::default()
        };
        insert_cards(tx, &[&cards]).await?;
    }
    let forwarded = texts.forwarded.filter(|_| changed.forwarded);
    if let (Some(text), Some(origin)) = (forwarded, forward) {
        edited.push(change_forward(tx, (id, channel), &text, now).await?);
        // Only a forward of something that is here can be passed on, and all others share one id.
        if origin.0.0.is_nil() {
            return Ok(changed.is_lost);
        }
        let copies: Vec<(MessageId, ChannelId)> = sqlx::query_as(
            "SELECT f.message_id, m.channel_id FROM message_forwards f JOIN messages m ON m.id = f.message_id
              WHERE f.origin_message_id = ? AND f.origin_channel_id = ? AND f.origin_created_at = ?
                AND f.origin_content = ? AND m.deleted_at IS NULL",
        )
        .bind(origin.0)
        .bind(origin.1)
        .bind(origin.2)
        .bind(origin.3)
        .fetch_all(&mut **tx)
        .await?;
        for (copy, at) in copies {
            edited.push(change_forward(tx, (copy, at), &text, now).await?);
        }
    } else if changed.content || changed.cards {
        edited.push(DetachedForward {
            channel_id: channel,
            message_id: id,
            op_seq: insert_message_op(tx, channel, id, "edit", None, now).await?,
        });
    }
    Ok(changed.is_lost)
}

/// What a forward came from: message, channel, time and text.
type Origin = (MessageId, ChannelId, i64, String);

/// Gives a forward another text of its original, also in the reports of it.
pub(in super::super) async fn change_forward(
    tx: &mut Transaction<'_, Sqlite>,
    (message_id, channel_id): (MessageId, ChannelId),
    text: &str,
    now: i64,
) -> anyhow::Result<DetachedForward> {
    let before = reported_copy(tx, message_id).await?;
    sqlx::query("UPDATE message_forwards SET origin_content = ? WHERE message_id = ?")
        .bind(text)
        .bind(message_id)
        .execute(&mut **tx)
        .await?;
    renew_report_copy(tx, message_id, before).await?;
    let op_seq = insert_message_op(tx, channel_id, message_id, "edit", None, now).await?;
    Ok(DetachedForward {
        channel_id,
        message_id,
        op_seq,
    })
}

async fn cards_of(conn: &mut SqliteConnection, id: MessageId) -> anyhow::Result<Vec<Card>> {
    use sqlx::Row;

    let rows = sqlx::query("SELECT * FROM message_embeds WHERE message_id = ? ORDER BY position")
        .bind(id)
        .fetch_all(&mut *conn)
        .await?;
    let fields: Vec<(i64, String, String, bool)> = sqlx::query_as(
        "SELECT position, name, value, inline FROM message_embed_fields WHERE message_id = ?
          ORDER BY position, field_index",
    )
    .bind(id)
    .fetch_all(&mut *conn)
    .await?;
    let mut cards = Vec::with_capacity(rows.len());
    for row in rows {
        let at: i64 = row.try_get("position")?;
        let of_it = fields.iter().filter(|(position, ..)| *position == at);
        cards.push(Card {
            title: row.try_get("title")?,
            description: row.try_get("description")?,
            url: row.try_get("url")?,
            color: row.try_get("color")?,
            author_name: row.try_get("author_name")?,
            author_url: row.try_get("author_url")?,
            footer: row.try_get("footer_text")?,
            timestamp_ms: row.try_get("embed_timestamp")?,
            image: row.try_get("image_url")?,
            thumbnail: row.try_get("thumbnail_url")?,
            fields: of_it
                .map(|(_, name, value, inline)| Field {
                    name: name.clone(),
                    value: value.clone(),
                    inline: *inline,
                })
                .collect(),
        });
    }
    Ok(cards)
}
