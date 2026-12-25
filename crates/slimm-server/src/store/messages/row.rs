// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The message row every message writer creates the same way: probe the id, take the next
//! `seq`, insert, name the author. Each writer then adds its own side-table rows.

use anyhow::Context;
use slimm_discord::ids::Kind;
use sqlx::SqliteConnection;

use crate::ids::{ChannelId, MessageId, Seq, UserId};
use crate::store::discord::ids::settle_number;
use crate::store::messages::message_reads::fetch_message_including_deleted;
use crate::store::private_thread_room::refuse_reopening;
use crate::store::{Message, Wake};

pub(in crate::store) struct NewRow<'a> {
    pub channel_id: ChannelId,
    pub author_id: UserId,
    pub id: MessageId,
    pub content: &'a str,
    pub reply_to_id: Option<MessageId>,
    pub now: i64,
    pub wake: Option<&'a Wake>,
}

/// What an earlier write under this id means for a send that reuses it.
pub(in crate::store) enum IdProbe {
    Free,
    Replay(Message),
    Conflict,
}

/// Includes tombstoned rows: the id is unique even after a delete, so a retry must match here, not 500 on INSERT.
pub(in crate::store) async fn probe_id(
    conn: &mut SqliteConnection,
    channel_id: ChannelId,
    author_id: UserId,
    id: MessageId,
) -> anyhow::Result<IdProbe> {
    Ok(
        match fetch_message_including_deleted(&mut *conn, id).await? {
            None => IdProbe::Free,
            Some(existing)
                if existing.channel_id == channel_id && existing.author_id == Some(author_id) =>
            {
                IdProbe::Replay(existing)
            }
            Some(_) => IdProbe::Conflict,
        },
    )
}

/// Whether a message in `channel_id` may answer `parent`, if it answers any. The foreign key only
/// proves that the parent exists somewhere, not that it is here; a deleted one still passes.
pub(in crate::store) async fn may_answer(
    conn: &mut SqliteConnection,
    channel_id: ChannelId,
    parent: Option<MessageId>,
) -> anyhow::Result<bool> {
    let Some(parent) = parent else {
        return Ok(true);
    };
    let parent_channel = sqlx::query_scalar!(
        r#"SELECT channel_id AS "channel_id!: ChannelId" FROM messages WHERE id = ?"#,
        parent
    )
    .fetch_optional(conn)
    .await?;
    Ok(parent_channel == Some(channel_id))
}

/// The channel was deleted before the message was stored.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ChannelGone;

impl std::fmt::Display for ChannelGone {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("the channel was deleted")
    }
}

impl std::error::Error for ChannelGone {}

/// Allocates the channel's next message `seq`, inserts the row and returns the message as stored.
pub(in crate::store) async fn insert_message_row(
    conn: &mut SqliteConnection,
    row: &NewRow<'_>,
) -> anyhow::Result<Message> {
    // RETURNING sees the updated row, so `next_seq - 1` is this message's seq.
    let place = sqlx::query!(
        r#"UPDATE channel_seq_counters SET next_seq = next_seq + 1
           WHERE channel_id = ?1 AND stream = 'message'
           RETURNING next_seq - 1 AS "seq!: i64",
                     EXISTS (SELECT 1 FROM channels WHERE id = ?1 AND deleted_at IS NOT NULL) AS "is_gone!: bool",
                     (EXISTS (SELECT 1 FROM discord_channel_extras WHERE channel_id = ?1
                              AND json_extract(body, '$.thread.archived_at') IS NOT NULL)
                      AND EXISTS (SELECT 1 FROM users
                                  WHERE id = ?2 AND (is_bot = 1 OR is_webhook = 1)))
                         AS "may_reopen!: bool""#,
        row.channel_id,
        row.author_id
    )
    .fetch_optional(&mut *conn)
    .await?
    .context("channel has no message sequence counter")?;
    // It was there when the caller's rights were checked, and whatever is in it now goes with it.
    if place.is_gone {
        return Err(ChannelGone.into());
    }
    if place.may_reopen {
        refuse_reopening(&mut *conn, row.channel_id).await?;
    }
    let seq = place.seq;

    sqlx::query!(
        r#"INSERT INTO messages (id, channel_id, author_id, seq, content, created_at, reply_to_id)
           VALUES (?, ?, ?, ?, ?, ?, ?)"#,
        row.id,
        row.channel_id,
        row.author_id,
        seq,
        row.content,
        row.now,
        row.reply_to_id
    )
    .execute(&mut *conn)
    .await?;

    settle_number(conn, Kind::Message, row.id.0, row.now).await?;
    if let Some(wake) = row.wake {
        crate::store::push_outbox::insert(conn, (row.id, row.now), wake).await?;
    }

    // Read in the insert's transaction so the echoed message matches a later fetch.
    let author_display_name = sqlx::query_scalar!(
        r#"SELECT display_name AS "display_name!: String"
           FROM users WHERE id = ? AND deleted_at IS NULL"#,
        row.author_id
    )
    .fetch_optional(&mut *conn)
    .await?;

    Ok(Message {
        id: row.id,
        channel_id: row.channel_id,
        author_id: Some(row.author_id),
        author_display_name,
        seq: Seq(seq),
        content: row.content.to_owned(),
        created_at: row.now,
        edited_at: None,
        reply_to_id: row.reply_to_id,
    })
}
