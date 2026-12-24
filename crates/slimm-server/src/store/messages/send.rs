// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The send half of the message write paths: idempotent insert, attachment linking, and the
//! in-transaction slow-mode check. Edit and delete live in [`super`].

use super::message_forwards::ForwardSource;
use super::row::{IdProbe, NewRow, insert_message_row, probe_id};
use super::{ModuleStamp, NewMessage, SendError, SendRules, Sent};
use crate::ids::{ChannelId, MessageId};
use crate::store::attachments::link_attachments;
use crate::store::read_state::mark_read_by_author;
use crate::store::{Store, now_ms};

impl Store {
    /// Sends a message. Idempotent by `id` within its `(channel, author)` scope;
    /// the per-scope `seq` is allocated in the same transaction as the insert. A
    /// reused id that belongs to a different channel or author is rejected rather
    /// than returned, so the idempotency path cannot leak a foreign message.
    ///
    /// [`Sent::fresh`] is what separates a first send from a retry of one, so
    /// the caller can run the once-per-message side effects (fan-out, a push
    /// wake) only for a message that is genuinely new.
    ///
    /// `attachment_ids` (sha256 hashes of already-uploaded attachments) are
    /// linked inside this same transaction, so a message is never visible
    /// with only some of its attachments recorded: either every id resolves
    /// and the whole send commits, or none of it does.
    ///
    /// Uses [`Store::begin_write`] (`BEGIN IMMEDIATE`) rather than a deferred
    /// transaction, because this reads the id before it writes. A deferred
    /// transaction that has already taken a read snapshot cannot promote
    /// itself to a writer once another connection holds the write lock;
    /// SQLite answers that with SQLITE_BUSY straight away, ignoring
    /// `busy_timeout`, because waiting could deadlock. Taking the write lock
    /// up front makes concurrent sends queue instead.
    pub async fn send_message(&self, msg: NewMessage<'_>) -> Result<Sent, SendError> {
        self.send_message_with(msg, SendRules::default()).await
    }

    /// [`Store::send_message`] that also refuses a fresh send inside `slow_mode_window_ms`
    /// of the author's last message in the channel, checked under the write lock so
    /// concurrent sends cannot all pass. The caller resolves the window and any exemption.
    pub async fn send_message_with_slow_mode(
        &self,
        msg: NewMessage<'_>,
        slow_mode_window_ms: Option<i64>,
    ) -> Result<Sent, SendError> {
        let rules = SendRules {
            slow_mode_window_ms,
            ..SendRules::default()
        };
        self.send_message_with(msg, rules).await
    }

    /// [`Store::send_message`] under `rules`.
    pub async fn send_message_with(
        &self,
        msg: NewMessage<'_>,
        rules: SendRules,
    ) -> Result<Sent, SendError> {
        self.send_message_stamped(msg, None, rules).await
    }

    /// [`Store::send_message`] for a message a module posted: the origin row
    /// commits in the same transaction as the message, so a failure leaves both
    /// or neither. A retry of an id that already landed returns the stored
    /// message without stamping it again.
    pub async fn send_module_message(
        &self,
        msg: NewMessage<'_>,
        stamp: &ModuleStamp<'_>,
    ) -> Result<Sent, SendError> {
        self.send_message_stamped(msg, Some(stamp), SendRules::default())
            .await
    }

    /// [`Store::send_module_message`] with the in-transaction slow-mode check of
    /// [`Store::send_message_with_slow_mode`], which also reads the message for the author.
    pub async fn send_module_message_with_slow_mode(
        &self,
        msg: NewMessage<'_>,
        stamp: &ModuleStamp<'_>,
        slow_mode_window_ms: Option<i64>,
    ) -> Result<Sent, SendError> {
        let rules = SendRules {
            slow_mode_window_ms,
            read_by_author: true,
        };
        self.send_message_stamped(msg, Some(stamp), rules).await
    }

    async fn send_message_stamped(
        &self,
        msg: NewMessage<'_>,
        stamp: Option<&ModuleStamp<'_>>,
        rules: SendRules,
    ) -> Result<Sent, SendError> {
        let NewMessage {
            channel_id,
            author_id,
            id,
            content,
            attachment_ids,
            spoiler_ids,
            reply_to_id,
            forward,
        } = msg;

        // Authorized before the write lock, never inside it; see `may_link`.
        for sha256 in attachment_ids {
            if !crate::store::attachment_access::may_link(self, author_id, sha256).await? {
                return Err(SendError::AttachmentNotFound);
            }
        }

        // BEGIN IMMEDIATE, never deferred; see the note on this function.
        let mut tx = self.begin_write().await?;

        match probe_id(&mut tx, channel_id, author_id, id).await? {
            IdProbe::Free => {}
            IdProbe::Replay(message) => {
                tx.commit().await?;
                return Ok(Sent {
                    message,
                    fresh: false,
                    author_read: None,
                });
            }
            IdProbe::Conflict => {
                tx.commit().await?;
                return Err(SendError::IdConflict);
            }
        }

        let now = now_ms();
        if let Some(window_ms) = rules.slow_mode_window_ms
            && let Some(retry_after_seconds) = crate::store::channel_slow_mode::retry_after_in_tx(
                &mut tx, channel_id, author_id, window_ms, now,
            )
            .await?
        {
            tx.commit().await?;
            return Err(SendError::SlowMode {
                retry_after_seconds,
            });
        }

        // The FK only proves the parent exists somewhere, so its channel is checked by hand; a soft-deleted parent still passes.
        if let Some(parent_id) = reply_to_id {
            let parent_channel = sqlx::query_scalar!(
                r#"SELECT channel_id AS "channel_id!: ChannelId" FROM messages WHERE id = ?"#,
                parent_id
            )
            .fetch_optional(&mut *tx)
            .await?;
            if parent_channel != Some(channel_id) {
                tx.commit().await?;
                return Err(SendError::InvalidReplyTarget);
            }
        }

        // The handler resolved the source before this lock; a delete that landed in between must not leave a copy.
        if let Some(source) = &forward
            && !forward_source_is_live(&mut tx, source).await?
        {
            tx.commit().await?;
            return Err(SendError::ForwardSourceGone);
        }

        let message = insert_message_row(
            &mut tx,
            &NewRow {
                channel_id,
                author_id,
                id,
                content,
                reply_to_id,
                now,
            },
        )
        .await?;

        if !attachment_ids.is_empty() {
            let forwarded_from = forward.as_ref().map(|source| source.named);
            link_attachments(
                &mut tx,
                id,
                author_id,
                attachment_ids,
                spoiler_ids,
                forwarded_from,
            )
            .await?;
        }

        if let Some(source) = &forward {
            crate::store::messages::message_forwards::insert_forward(&mut tx, id, &source.origin)
                .await?;
        }

        if let Some(stamp) = stamp {
            sqlx::query!(
                "INSERT INTO module_message_origins (message_id, module_id, module_name, background) VALUES (?, ?, ?, ?)",
                id,
                stamp.module_id,
                stamp.module_name,
                stamp.background
            )
            .execute(&mut *tx)
            .await?;
        }

        let author_read = match rules.read_by_author {
            true => mark_read_by_author(&mut tx, author_id, &message).await,
            false => None,
        };

        tx.commit().await?;
        if !attachment_ids.is_empty() {
            self.touch_attachment_links();
        }
        Ok(Sent {
            message,
            fresh: true,
            author_read,
        })
    }
}

async fn forward_source_is_live(
    tx: &mut sqlx::SqliteConnection,
    source: &ForwardSource,
) -> Result<bool, sqlx::Error> {
    sqlx::query_scalar!(
        r#"SELECT EXISTS(SELECT 1 FROM messages m
                         LEFT JOIN message_forwards f ON f.message_id = m.id
                         WHERE m.id = ?1 AND m.deleted_at IS NULL AND f.origin_removed_at IS NULL)
              AND EXISTS(SELECT 1 FROM messages WHERE id = ?2 AND deleted_at IS NULL)
              AS "live!: bool""#,
        source.named,
        source.origin.message_id
    )
    .fetch_one(tx)
    .await
}

impl Store {
    /// Whether the message was soft-deleted, so a retried send of it can answer with its tombstone and do nothing else.
    pub async fn message_is_deleted(&self, id: MessageId) -> anyhow::Result<bool> {
        Ok(sqlx::query_scalar!(
            r#"SELECT deleted_at IS NOT NULL AS "deleted!: bool" FROM messages WHERE id = ?"#,
            id
        )
        .fetch_optional(&self.pool)
        .await?
        .unwrap_or(false))
    }
}
