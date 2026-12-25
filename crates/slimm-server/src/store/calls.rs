// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What happened to a DM call, recorded so a call nobody answered leaves a
//! trace.
//!
//! Every part of ringing before this was ephemeral - the ring lives in memory,
//! `sweeps::sweep_stale_call_rings` tears it down after the timeout, and
//! nothing was written anywhere - so a missed call was invisible to the person
//! who missed it, which is exactly the case that needed to be visible.
//!
//! Carried by a message rather than a log of its own, because a call is an
//! event in a conversation and the transcript is where a person looks for what
//! happened in one. Riding a message also means this inherits ordering,
//! pagination, sync, unread state and notification without any of them
//! learning about calls. [`Store::record_call`] therefore mirrors
//! [`super::apps::Store::send_app_message`]: the same per-channel `seq`
//! allocation and side-table insert in one transaction.
//!
//! Unlike every other message writer here, the author is the **caller** even
//! for a call the caller missed being answered. Someone has to own the row,
//! there is no system author in this schema, and attributing "you called and
//! nobody picked up" to the person who called is the reading that matches what
//! happened.

use sqlx::QueryBuilder;

use super::messages::message_ops::insert_message_op;
use super::messages::message_reads::fetch_message;
use super::messages::row::{NewRow, insert_message_row};
use super::read_state::mark_read_by_author;
use super::{Message, Sent, Store, Wake, now_ms};
use crate::ids::{ChannelId, MessageId, UserId};

/// How a DM call ended, and how long it lasted if it happened at all.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CallRecord {
    pub caller_id: Option<UserId>,
    pub outcome: String,
    /// Null for every outcome but `answered`: nothing lasted any time when
    /// nobody picked up.
    pub duration_ms: Option<i64>,
    pub created_at: i64,
}

/// An answered call's record after it was given its length.
#[derive(Debug, Clone)]
pub struct CallLength {
    pub message: Message,
    pub record: CallRecord,
    /// The record's edit in the message op stream, which is how offline clients learn of it.
    pub op_seq: i64,
}

impl Store {
    /// Each DM's newest answered call since `since`, where it still has no length:
    /// `(channel, record, answered at)`.
    pub async fn unfinished_answered_calls(
        &self,
        since: i64,
    ) -> anyhow::Result<Vec<(ChannelId, MessageId, i64)>> {
        let rows = sqlx::query!(
            r#"SELECT c.channel_id AS "channel_id!: ChannelId",
                      c.message_id AS "message_id!: MessageId",
                      c.created_at AS "created_at!"
               FROM call_records c
               WHERE c.outcome = 'answered' AND c.duration_ms IS NULL AND c.created_at >= ?
                 AND NOT EXISTS (SELECT 1 FROM call_records n
                                 WHERE n.channel_id = c.channel_id AND n.outcome = 'answered'
                                   AND n.created_at > c.created_at)"#,
            since
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|r| (r.channel_id, r.message_id, r.created_at))
            .collect())
    }

    /// Gives an answered call's record its length, unless it already holds one at least as long.
    ///
    /// The record is a message, so this is an edit in the channel's op stream. `None` when
    /// nothing changed: the message is gone, or a longer length was stored first.
    pub async fn set_call_duration(
        &self,
        message_id: MessageId,
        duration_ms: i64,
    ) -> anyhow::Result<Option<CallLength>> {
        let mut tx = self.begin_write().await?;
        let updated = sqlx::query!(
            r#"UPDATE call_records SET duration_ms = ?
               WHERE message_id = ? AND outcome = 'answered'
                 AND (duration_ms IS NULL OR duration_ms < ?)
               RETURNING channel_id AS "channel_id!: ChannelId",
                         caller_id AS "caller_id: UserId",
                         outcome AS "outcome!", created_at AS "created_at!""#,
            duration_ms,
            message_id,
            duration_ms
        )
        .fetch_optional(&mut *tx)
        .await?;
        let Some(row) = updated else {
            return Ok(None);
        };
        let Some(message) = fetch_message(&mut *tx, message_id).await? else {
            return Ok(None);
        };
        let op_seq =
            insert_message_op(&mut tx, row.channel_id, message_id, "edit", None, now_ms()).await?;
        tx.commit().await?;
        Ok(Some(CallLength {
            message,
            op_seq,
            record: CallRecord {
                caller_id: row.caller_id,
                outcome: row.outcome,
                duration_ms: Some(duration_ms),
                created_at: row.created_at,
            },
        }))
    }

    /// Writes the message that carries a finished call, and the record itself.
    ///
    /// The message content is deliberately empty. What to say about a call is
    /// a rendering decision that depends on which side is reading it - "missed
    /// call" and "you called, no answer" are the same row - so the text is the
    /// client's to choose and nothing here freezes one reading into storage.
    ///
    /// Not idempotent by caller-supplied id, unlike the other message writers:
    /// nothing outside the server ever asks for one of these, and every call
    /// site is a ring reaching exactly one terminal state once.
    pub async fn record_call(
        &self,
        channel_id: ChannelId,
        caller_id: UserId,
        outcome: &str,
        duration_ms: Option<i64>,
        wake: Option<Wake>,
    ) -> anyhow::Result<(Sent, CallRecord)> {
        let now = now_ms();
        let id = MessageId::generate();
        let mut tx = self.begin_write().await?;

        let message = insert_message_row(
            &mut tx,
            &NewRow {
                channel_id,
                author_id: caller_id,
                id,
                content: "",
                reply_to_id: None,
                now,
                wake: wake.as_ref(),
            },
        )
        .await?;

        sqlx::query!(
            r#"INSERT INTO call_records
                   (message_id, channel_id, caller_id, outcome, duration_ms, created_at)
               VALUES (?, ?, ?, ?, ?, ?)"#,
            id,
            channel_id,
            caller_id,
            outcome,
            duration_ms,
            now
        )
        .execute(&mut *tx)
        .await?;

        let author_read = mark_read_by_author(&mut tx, caller_id, &message).await;
        tx.commit().await?;
        let record = CallRecord {
            caller_id: Some(caller_id),
            outcome: outcome.to_owned(),
            duration_ms,
            created_at: now,
        };
        let sent = Sent {
            message,
            fresh: true,
            author_read,
        };
        Ok((sent, record))
    }

    /// Call records for a page of messages in one query, the same batch-enrich
    /// shape reactions, code runs and app surfaces use. Only messages that
    /// actually carry a call appear.
    pub async fn calls_for_messages(
        &self,
        message_ids: &[MessageId],
    ) -> anyhow::Result<Vec<(MessageId, CallRecord)>> {
        if message_ids.is_empty() {
            return Ok(Vec::new());
        }
        use sqlx::Row;

        let mut builder = QueryBuilder::new(
            "SELECT message_id, caller_id, outcome, duration_ms, created_at \
             FROM call_records WHERE message_id IN (",
        );
        let mut separated = builder.separated(", ");
        for id in message_ids {
            separated.push_bind(*id);
        }
        builder.push(")");
        let rows = builder.build().fetch_all(&self.pool).await?;

        rows.into_iter()
            .map(|row| {
                let message_id: MessageId = row.try_get("message_id")?;
                Ok((
                    message_id,
                    CallRecord {
                        caller_id: row.try_get("caller_id")?,
                        outcome: row.try_get("outcome")?,
                        duration_ms: row.try_get("duration_ms")?,
                        created_at: row.try_get("created_at")?,
                    },
                ))
            })
            .collect()
    }
}
