// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ending a poll before its time.

use super::reads::outcome_in;
use super::{PollKind, Store, VoteOutcome, now_ms};
use crate::ids::MessageId;

/// What [`Store::end_poll`] found.
#[derive(Debug)]
pub enum PollEnd {
    /// Ended by this call, at this moment and with this count.
    Ended {
        at: i64,
        outcome: VoteOutcome,
    },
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
            r#"SELECT close_at, ranked AS "ranked: bool", multiple AS "multiple: bool"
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
            "UPDATE polls SET close_at = ? WHERE message_id = ?",
            at,
            message_id
        )
        .execute(&mut *tx)
        .await?;
        let outcome = outcome_in(
            &mut tx,
            message_id,
            PollKind::of(poll.ranked, poll.multiple),
        )
        .await?;
        tx.commit().await?;
        Ok(PollEnd::Ended { at, outcome })
    }
}
