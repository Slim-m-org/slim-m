// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The text of voice messages, written by the background worker in
//! `crate::voice_transcripts`. See migrations 0188, 0189, 0191, 0201 and 0232. One per blob, since the same
//! bytes say the same words, but only a link that is a voice message shows it (0194).

use anyhow::Context;

use super::{Store, now_ms};
use crate::ids::{ChannelId, MessageId};
use crate::media::to_hex;

#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum TranscriptStatus {
    Pending,
    Ready,
    Failed,
}

impl TranscriptStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Pending => "pending",
            Self::Ready => "ready",
            Self::Failed => "failed",
        }
    }

    pub(super) fn parse(raw: &str) -> Option<Self> {
        match raw {
            "pending" => Some(Self::Pending),
            "ready" => Some(Self::Ready),
            "failed" => Some(Self::Failed),
            _ => None,
        }
    }
}

/// What a reader sees under a voice message.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct VoiceTranscript {
    pub status: TranscriptStatus,
    pub text: String,
}

impl VoiceTranscript {
    pub(super) fn from_columns(status: Option<String>, text: Option<String>) -> Option<Self> {
        Some(Self {
            status: TranscriptStatus::parse(&status?)?,
            text: text.unwrap_or_default(),
        })
    }
}

/// How one attempt at a voice transcript ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum TranscriptOutcome<'a> {
    Heard {
        text: &'a str,
        language: Option<&'a str>,
    },
    /// The listener refused the clip, so it is never tried again.
    Refused,
    /// The clip kept failing; it is tried again once `retry_at` (ms) passes. `unreadable` when its
    /// bytes could not be read, so a restart that finds them readable tries it sooner.
    GaveUp { retry_at: i64, unreadable: bool },
}

/// SQL that is true for the `attachment_text` row aliased `t`, read through the link aliased `ma`,
/// unless its words are a voice transcript that link does not show: a plain file, or transcripts off.
pub(super) const TRANSCRIPT_TEXT_SHOWN: &str = "(NOT EXISTS (SELECT 1 FROM attachment_transcripts vt \
     WHERE vt.sha256 = t.sha256) \
     OR (ma.voice_duration_ms IS NOT NULL \
         AND (SELECT transcribe_voice_messages FROM space_settings WHERE id = 1) = 1))";

/// A voice message waiting to be transcribed.
#[derive(Debug, Clone)]
pub struct VoiceCandidate {
    pub sha256: Vec<u8>,
    pub hex: String,
    pub size: i64,
    /// Failed before and now due again, so one more failure gives up again.
    pub given_up: bool,
}

impl Store {
    /// Whether the server transcribes voice messages.
    pub async fn transcribe_voice_messages(&self) -> anyhow::Result<bool> {
        let on = sqlx::query_scalar!(
            r#"SELECT transcribe_voice_messages AS "v!: bool" FROM space_settings WHERE id = 1"#
        )
        .fetch_optional(&self.pool)
        .await
        .context("read the voice transcript setting")?;
        Ok(on.unwrap_or(false))
    }

    pub async fn set_transcribe_voice_messages(&self, on: bool) -> anyhow::Result<()> {
        let now = now_ms();
        sqlx::query!(
            "UPDATE space_settings SET transcribe_voice_messages = ?, updated_at = ? WHERE id = 1",
            on,
            now
        )
        .execute(&self.writer)
        .await
        .context("set the voice transcript setting")?;
        Ok(())
    }

    /// The newest clips some live, unencrypted voice message carries with no finished transcript,
    /// or one given up on whose retry time has come. `skip` holds the ones backing off.
    pub async fn voice_awaiting_transcript(
        &self,
        limit: i64,
        skip: &[Vec<u8>],
    ) -> anyhow::Result<Vec<VoiceCandidate>> {
        let skip: Vec<String> = skip.iter().map(|sha| to_hex(sha)).collect();
        let (skip, now) = (serde_json::to_string(&skip)?, now_ms());
        let rows = sqlx::query!(
            r#"SELECT a.sha256 AS "sha256!: Vec<u8>", a.size AS "size!",
                      t.status IS 'failed' AS "given_up!: bool"
               FROM attachments a
               LEFT JOIN attachment_transcripts t ON t.sha256 = a.sha256
               WHERE a.sha256 IN (SELECT ma.sha256 FROM message_attachments ma
                                    JOIN messages m ON m.id = ma.message_id
                                   WHERE ma.voice_duration_ms IS NOT NULL
                                     AND m.is_encrypted = 0 AND m.deleted_at IS NULL)
                 AND (t.sha256 IS NULL OR t.status = 'pending'
                      OR (t.status = 'failed' AND t.retry_at <= ?))
                 AND lower(hex(a.sha256)) NOT IN (SELECT value FROM json_each(?))
               ORDER BY a.created_at DESC LIMIT ?"#,
            now,
            skip,
            limit
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|r| VoiceCandidate {
                hex: to_hex(&r.sha256),
                sha256: r.sha256,
                size: r.size,
                given_up: r.given_up,
            })
            .collect())
    }

    /// The clips given up on because their bytes could not be read, still waiting for their next
    /// try and still carried by a live, unencrypted voice message.
    pub async fn unreadable_given_up_clips(&self) -> anyhow::Result<Vec<VoiceCandidate>> {
        let rows = sqlx::query!(
            r#"SELECT a.sha256 AS "sha256!: Vec<u8>", a.size AS "size!"
               FROM attachment_transcripts t JOIN attachments a ON a.sha256 = t.sha256
               WHERE t.status = 'failed' AND t.unreadable = 1 AND t.retry_at > 0
                 AND a.sha256 IN (SELECT ma.sha256 FROM message_attachments ma
                                    JOIN messages m ON m.id = ma.message_id
                                   WHERE ma.voice_duration_ms IS NOT NULL
                                     AND m.is_encrypted = 0 AND m.deleted_at IS NULL)"#
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|r| VoiceCandidate {
                hex: to_hex(&r.sha256),
                sha256: r.sha256,
                size: r.size,
                given_up: true,
            })
            .collect())
    }

    /// Makes a clip given up on because it could not be read due for its next try now; whether it
    /// was still waiting.
    pub async fn retry_unreadable_clip(&self, sha256: &[u8]) -> anyhow::Result<bool> {
        let due = sqlx::query!(
            "UPDATE attachment_transcripts SET retry_at = 0
             WHERE sha256 = ? AND status = 'failed' AND unreadable = 1 AND retry_at > 0",
            sha256
        )
        .execute(&self.writer)
        .await?
        .rows_affected();
        Ok(due == 1)
    }

    /// Marks the start of work, so readers see "transcribing". False when the clip already had a row.
    pub async fn begin_voice_transcript(&self, sha256: &[u8]) -> anyhow::Result<bool> {
        let now = now_ms();
        let started = sqlx::query!(
            "INSERT INTO attachment_transcripts (sha256, status, updated_at)
             SELECT ?, 'pending', ? WHERE EXISTS (SELECT 1 FROM attachments WHERE sha256 = ?)
             ON CONFLICT (sha256) DO NOTHING",
            sha256,
            now,
            sha256
        )
        .execute(&self.writer)
        .await?
        .rows_affected();
        Ok(started == 1)
    }

    /// Takes back a `pending` mark the listener never acted on, so the message is not shown
    /// transcribing; answers whether there was one. The clip's count of failures stays.
    pub async fn abandon_voice_transcript(&self, sha256: &[u8]) -> anyhow::Result<bool> {
        let removed = sqlx::query!(
            "DELETE FROM attachment_transcripts WHERE sha256 = ? AND status = 'pending'",
            sha256
        )
        .execute(&self.writer)
        .await?
        .rows_affected();
        Ok(removed > 0)
    }

    /// Counts one more failure of a clip by a listener that took it, and answers how many there
    /// have been since it last settled. `None` when the blob is gone.
    pub async fn count_voice_transcript_failure(
        &self,
        sha256: &[u8],
    ) -> anyhow::Result<Option<u32>> {
        let attempts = sqlx::query_scalar!(
            r#"INSERT INTO voice_transcript_attempts (sha256, attempts)
               SELECT ?, 1 WHERE EXISTS (SELECT 1 FROM attachments WHERE sha256 = ?)
               ON CONFLICT (sha256) DO UPDATE SET attempts = attempts + 1
               RETURNING attempts AS "attempts!: i64""#,
            sha256,
            sha256
        )
        .fetch_optional(&self.writer)
        .await?;
        Ok(attempts.map(|n| u32::try_from(n).unwrap_or(u32::MAX)))
    }

    /// Settles a transcript, clears its count of failures and indexes its words for search, in
    /// one write. A no-op if the blob was swept meanwhile.
    pub async fn finish_voice_transcript(
        &self,
        sha256: &[u8],
        outcome: TranscriptOutcome<'_>,
    ) -> anyhow::Result<Option<VoiceTranscript>> {
        let (status, text, language, retry_at, unreadable) = match outcome {
            TranscriptOutcome::Heard { text, language } => {
                (TranscriptStatus::Ready, text, language, None, false)
            }
            TranscriptOutcome::Refused => (TranscriptStatus::Failed, "", None, None, false),
            TranscriptOutcome::GaveUp {
                retry_at,
                unreadable,
            } => (
                TranscriptStatus::Failed,
                "",
                None,
                Some(retry_at),
                unreadable,
            ),
        };
        let (now, status_text) = (now_ms(), status.as_str());
        let mut tx = self.begin_write().await?;
        let written = sqlx::query!(
            "INSERT INTO attachment_transcripts
                 (sha256, status, text, language, updated_at, retry_at, unreadable)
             SELECT ?, ?, ?, ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM attachments WHERE sha256 = ?)
             ON CONFLICT (sha256) DO UPDATE SET status = excluded.status, text = excluded.text,
                 language = excluded.language, updated_at = excluded.updated_at,
                 retry_at = excluded.retry_at, unreadable = excluded.unreadable",
            sha256,
            status_text,
            text,
            language,
            now,
            retry_at,
            unreadable,
            sha256
        )
        .execute(&mut *tx)
        .await?
        .rows_affected();
        if written == 0 {
            return Ok(None);
        }
        sqlx::query!(
            "DELETE FROM voice_transcript_attempts WHERE sha256 = ?",
            sha256
        )
        .execute(&mut *tx)
        .await?;
        let indexed = (status == TranscriptStatus::Ready && !text.is_empty()).then_some(text);
        Self::record_attachment_text_in(&mut tx, sha256, indexed).await?;
        tx.commit().await?;
        Ok(Some(VoiceTranscript {
            status,
            text: text.to_owned(),
        }))
    }

    /// The live, unencrypted voice messages carrying `sha256`, for telling their readers.
    pub async fn voice_messages_with_clip(
        &self,
        sha256: &[u8],
    ) -> anyhow::Result<Vec<(ChannelId, MessageId)>> {
        let rows = sqlx::query!(
            r#"SELECT m.channel_id AS "channel_id!: ChannelId", m.id AS "message_id!: MessageId"
               FROM message_attachments ma JOIN messages m ON m.id = ma.message_id
               WHERE ma.sha256 = ? AND ma.voice_duration_ms IS NOT NULL
                 AND m.is_encrypted = 0 AND m.deleted_at IS NULL"#,
            sha256
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|r| (r.channel_id, r.message_id))
            .collect())
    }
}
