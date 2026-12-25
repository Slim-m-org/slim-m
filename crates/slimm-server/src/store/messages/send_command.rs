// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A message whose text was a command: stored as one already deleted, with the command.
//!
//! It is stored at all so that a retry finds it. One transaction, so that no crash can leave
//! the text to be read, or the text gone and the command lost. It gets no `message_ops` row,
//! because no reader ever had it.

use sha2::{Digest, Sha256};
use uuid::Uuid;

use super::row::{IdProbe, NewRow, insert_message_row, probe_id};
use super::{SendError, Sent};
use crate::ids::{InteractionId, MessageId};
use crate::store::channel_slow_mode::retry_after_in_tx;
use crate::store::interactions::insert_interaction;
use crate::store::{Interaction, Store, now_ms};

impl InteractionId {
    /// The command typed as message `id`: the same on every retry, and never a message's own id.
    pub fn of_typed(id: MessageId) -> Self {
        let digest = Sha256::new()
            .chain_update(b"typed command")
            .chain_update(id.0)
            .finalize();
        let mut bytes = [0; 16];
        bytes.copy_from_slice(&digest[..16]);
        Self(Uuid::from_bytes(bytes))
    }
}

impl Store {
    /// Idempotent by `id` like [`Store::send_message`]; a message already there is left alone.
    pub async fn send_command(
        &self,
        id: MessageId,
        command: &Interaction,
        slow_mode_window_ms: Option<i64>,
    ) -> Result<Sent, SendError> {
        let (channel_id, author_id) = (command.channel_id, command.clicker_id);
        let mut tx = self.begin_write().await?;
        match probe_id(&mut tx, channel_id, author_id, id).await? {
            IdProbe::Free => {}
            IdProbe::Replay(message) => {
                let fresh = false;
                return Ok(Sent {
                    message,
                    fresh,
                    author_read: None,
                });
            }
            IdProbe::Conflict => return Err(SendError::IdConflict),
        }
        let now = now_ms();
        if let Some(window) = slow_mode_window_ms
            && let Some(retry_after_seconds) =
                retry_after_in_tx(&mut tx, channel_id, author_id, window, now).await?
        {
            return Err(SendError::SlowMode {
                retry_after_seconds,
            });
        }
        let row = NewRow {
            channel_id,
            author_id,
            id,
            content: "",
            reply_to_id: None,
            now,
            wake: None,
        };
        let message = insert_message_row(&mut tx, &row).await?;
        sqlx::query("UPDATE messages SET deleted_at = ? WHERE id = ?")
            .bind(now)
            .bind(id)
            .execute(&mut *tx)
            .await?;
        if !insert_interaction(&mut tx, command).await? {
            return Err(SendError::IdConflict);
        }
        tx.commit().await?;
        let fresh = true;
        Ok(Sent {
            message,
            fresh,
            author_read: None,
        })
    }

    /// Whether the command typed as message `id` was stored and never reached its bot.
    pub async fn command_is_waiting(&self, id: MessageId) -> anyhow::Result<bool> {
        let waiting = "SELECT 1 FROM interactions WHERE id = ? AND handed_over_at IS NULL";
        let found = sqlx::query(waiting).bind(InteractionId::of_typed(id));
        Ok(found.fetch_optional(&self.pool).await?.is_some())
    }

    /// Takes the one right to hand `command` to its bot; the stored form of it, or `None`
    /// when that was done or another command is stored under its id.
    pub async fn take_command(&self, command: &Interaction) -> anyhow::Result<Option<Interaction>> {
        let taken = sqlx::query(
            "UPDATE interactions SET handed_over_at = ?
             WHERE id = ? AND handed_over_at IS NULL AND bot_id = ? AND custom_id = ?",
        )
        .bind(now_ms())
        .bind(command.id)
        .bind(command.bot_id)
        .bind(&command.custom_id)
        .execute(&self.writer)
        .await?;
        match taken.rows_affected() {
            0 => Ok(None),
            _ => self.interaction(command.id).await,
        }
    }
}
