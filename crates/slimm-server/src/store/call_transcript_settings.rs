// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The Space's transcription settings and each member's acknowledgement of the notice.

use anyhow::Context;

use super::call_transcripts::TranscriptionMode;
use super::{Store, now_ms};
use crate::ids::UserId;

impl Store {
    /// The Space's transcription mode; `off` when the row is missing.
    pub async fn call_transcription(&self) -> anyhow::Result<TranscriptionMode> {
        let raw = sqlx::query_scalar!(
            r#"SELECT call_transcription AS "v!: String" FROM space_settings WHERE id = 1"#
        )
        .fetch_optional(&self.pool)
        .await
        .context("read call transcription")?;
        Ok(raw
            .as_deref()
            .and_then(TranscriptionMode::parse)
            .unwrap_or(TranscriptionMode::Off))
    }

    pub async fn set_call_transcription(&self, mode: TranscriptionMode) -> anyhow::Result<()> {
        let (mode, now) = (mode.as_str(), now_ms());
        sqlx::query!(
            "UPDATE space_settings SET call_transcription = ?, updated_at = ? WHERE id = 1",
            mode,
            now
        )
        .execute(&self.writer)
        .await
        .context("set call transcription")?;
        Ok(())
    }

    /// Days a finished transcript is kept; `None` keeps it forever.
    pub async fn call_transcript_retention_days(&self) -> anyhow::Result<Option<i64>> {
        let days = sqlx::query_scalar!(
            r#"SELECT call_transcript_retention_days AS "v: i64" FROM space_settings WHERE id = 1"#
        )
        .fetch_optional(&self.pool)
        .await
        .context("read call transcript retention")?;
        Ok(days.flatten())
    }

    pub async fn set_call_transcript_retention_days(
        &self,
        days: Option<i64>,
    ) -> anyhow::Result<()> {
        let now = now_ms();
        sqlx::query!(
            "UPDATE space_settings SET call_transcript_retention_days = ?, updated_at = ? WHERE id = 1",
            days,
            now
        )
        .execute(&self.writer)
        .await
        .context("set call transcript retention")?;
        Ok(())
    }

    /// When the member acknowledged the notice that the Space transcribes calls.
    pub async fn transcription_notice_acknowledged_at(
        &self,
        user: UserId,
    ) -> anyhow::Result<Option<i64>> {
        let at = sqlx::query_scalar!(
            r#"SELECT transcription_notice_ack_at AS "v: i64" FROM users WHERE id = ?"#,
            user
        )
        .fetch_optional(&self.pool)
        .await
        .context("read transcription notice acknowledgement")?;
        Ok(at.flatten())
    }

    /// Records the acknowledgement; a repeat keeps the first time unless the notice changed since.
    pub async fn acknowledge_transcription_notice(&self, user: UserId) -> anyhow::Result<()> {
        let now = now_ms();
        sqlx::query!(
            "UPDATE users SET transcription_notice_ack_at = ?1
             WHERE id = ?2 AND (transcription_notice_ack_at IS NULL OR transcription_notice_ack_at <
                 COALESCE((SELECT transcription_notice_revised_at FROM space_settings WHERE id = 1), 0))",
            now,
            user
        )
        .execute(&self.writer)
        .await
        .context("acknowledge transcription notice")?;
        Ok(())
    }
}
