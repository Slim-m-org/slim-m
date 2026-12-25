// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! How polls end: before their time by their author, or by themselves.

use super::reads::outcome_in;
use super::{PollKind, Store, VoteOutcome, now_ms};
use crate::ids::{ChannelId, MessageId};

/// How many ends one pass tells at most; the rest waits for the next.
const ENDS_AT_ONCE: i64 = 100;

/// A poll that is over and whose end nobody was told yet.
#[derive(Debug)]
pub struct EndedPoll {
    pub channel_id: ChannelId,
    pub message_id: MessageId,
    pub at: i64,
    pub outcome: VoteOutcome,
}

/// What [`Store::end_poll`] found.
#[derive(Debug)]
pub enum PollEnd {
    /// Ended by this call, with this count.
    Ended(EndedPoll),
    /// Over already, which a retry is told too.
    WasOver,
    NoPoll,
}

impl Store {
    /// Ends a poll now, whatever end it had. Its last count is read under the same lock, so no
    /// vote can come between.
    pub async fn end_poll(&self, message_id: MessageId) -> anyhow::Result<PollEnd> {
        let mut tx = self.begin_write().await?;
        let poll = sqlx::query!(
            r#"SELECT channel_id AS "channel_id: ChannelId", close_at,
                      ranked AS "ranked: bool", multiple AS "multiple: bool"
               FROM polls WHERE message_id = ?"#,
            message_id
        );
        let Some(poll) = poll.fetch_optional(&mut *tx).await? else {
            return Ok(PollEnd::NoPoll);
        };
        let at = now_ms();
        if poll.close_at.is_some_and(|close_at| close_at <= at) {
            return Ok(PollEnd::WasOver);
        }
        sqlx::query!(
            "UPDATE polls SET close_at = ?, end_told = 1 WHERE message_id = ?",
            at,
            message_id
        )
        .execute(&mut *tx)
        .await?;
        let kind = PollKind::of(poll.ranked, poll.multiple);
        let outcome = outcome_in(&mut tx, message_id, kind).await?;
        tx.commit().await?;
        Ok(PollEnd::Ended(EndedPoll {
            channel_id: poll.channel_id,
            message_id,
            at,
            outcome,
        }))
    }

    /// When the earliest poll whose end nobody was told runs out, in ms.
    pub(crate) async fn next_poll_end_at(&self) -> anyhow::Result<Option<i64>> {
        Ok(sqlx::query_scalar(
            "SELECT MIN(close_at) FROM polls WHERE end_told = 0 AND close_at IS NOT NULL",
        )
        .fetch_one(&self.pool)
        .await?)
    }

    /// Takes the polls that ran out since `since` and were not told yet, oldest first; each
    /// comes back once. Those that ran out before it count as told from now on.
    pub async fn take_ended_polls(&self, since: i64) -> anyhow::Result<Vec<EndedPoll>> {
        let now = now_ms();
        let waiting = sqlx::query_scalar!(
            r#"SELECT EXISTS (SELECT 1 FROM polls
                 WHERE end_told = 0 AND close_at IS NOT NULL AND close_at <= ?) AS "waiting!: bool""#,
            now
        );
        // Most passes find nothing and must not take the write lock for it.
        if !waiting.fetch_one(&self.pool).await? {
            return Ok(Vec::new());
        }
        let mut tx = self.begin_write().await?;
        sqlx::query!(
            "UPDATE polls SET end_told = 1
             WHERE end_told = 0 AND close_at IS NOT NULL AND close_at < ?",
            since
        )
        .execute(&mut *tx)
        .await?;
        let due = sqlx::query!(
            r#"SELECT message_id AS "message_id!: MessageId", channel_id AS "channel_id: ChannelId",
                      close_at AS "close_at!: i64", ranked AS "ranked: bool", multiple AS "multiple: bool"
               FROM polls WHERE end_told = 0 AND close_at IS NOT NULL AND close_at <= ?
               ORDER BY close_at LIMIT ?"#,
            now,
            ENDS_AT_ONCE
        )
        .fetch_all(&mut *tx)
        .await?;
        let mut ended = Vec::with_capacity(due.len());
        for poll in due {
            sqlx::query!(
                "UPDATE polls SET end_told = 1 WHERE message_id = ?",
                poll.message_id
            )
            .execute(&mut *tx)
            .await?;
            let kind = PollKind::of(poll.ranked, poll.multiple);
            ended.push(EndedPoll {
                channel_id: poll.channel_id,
                message_id: poll.message_id,
                at: poll.close_at,
                outcome: outcome_in(&mut tx, poll.message_id, kind).await?,
            });
        }
        tx.commit().await?;
        Ok(ended)
    }
}
