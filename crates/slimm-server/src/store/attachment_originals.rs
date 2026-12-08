// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The uploaded original kept beside a compressed attachment, when the space
//! asks for it. The compressed copy is the attachment; the original is only
//! offered as a download.

use super::attachments::OriginalInfo;
use super::{Store, now_ms};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;

/// What the store needs to describe a kept original.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeptOriginal {
    pub size: i64,
    pub content_type: String,
    pub filename: String,
}

/// Inserts the `attachments` row and the uploader's claim in the caller's transaction.
///
/// Idempotent by content hash: re-uploading existing bytes keeps the first row and its
/// filename, and only refreshes `created_at`, which the orphan sweep measures its grace
/// window from. `key_version` and `is_encrypted` are written as 0 explicitly because v1 is
/// transport-only encryption; the column default 0002 chose is never relied on.
///
/// The uploader's claim follows their latest upload: its filename, and no voice mark until
/// [`Store::store_voice_attachment`] sets one again.
pub(super) async fn insert_attachment(
    tx: &mut sqlx::Transaction<'_, sqlx::Sqlite>,
    sha256: &[u8],
    size: i64,
    content_type: &str,
    filename: &str,
    uploader: Option<UserId>,
) -> Result<(), sqlx::Error> {
    let now = now_ms();
    sqlx::query!(
        "INSERT INTO attachments (sha256, size, content_type, key_version, is_encrypted, filename, created_at)
         VALUES (?, ?, ?, 0, 0, ?, ?)
         ON CONFLICT (sha256) DO UPDATE SET created_at = excluded.created_at",
        sha256,
        size,
        content_type,
        filename,
        now
    )
    .execute(&mut **tx)
    .await?;
    if let Some(uploader) = uploader {
        sqlx::query!(
            "INSERT INTO attachment_uploaders (sha256, uploaded_by, uploaded_at, filename)
             VALUES (?, ?, ?, ?)
             ON CONFLICT (sha256, uploaded_by)
             DO UPDATE SET filename = excluded.filename, uploaded_at = excluded.uploaded_at,
                           voice_duration_ms = NULL, voice_waveform = NULL",
            sha256,
            uploader,
            now,
            filename
        )
        .execute(&mut **tx)
        .await?;
    }
    Ok(())
}

impl Store {
    /// [`Store::store_attachment`] that also records the original kept beside it, as `uploader`'s; with none it belongs to no one and is served to no one.
    /// A copy already holding an original keeps that one, whoever it belongs to.
    pub async fn store_attachment_with_original(
        &self,
        sha256: &[u8],
        size: i64,
        content_type: &str,
        filename: &str,
        uploader: Option<UserId>,
        original: &KeptOriginal,
    ) -> anyhow::Result<()> {
        let mut tx = self.begin_write().await?;
        insert_attachment(&mut tx, sha256, size, content_type, filename, uploader).await?;
        sqlx::query!(
            "UPDATE attachments SET original_size = ?, original_content_type = ?, original_filename = ?,
                                    original_uploaded_by = ?
             WHERE sha256 = ? AND original_size = 0",
            original.size,
            original.content_type,
            original.filename,
            uploader,
            sha256
        )
        .execute(&mut *tx)
        .await?;
        tx.commit().await?;
        Ok(())
    }

    /// Whether a copy of these bytes already keeps an original, whose file must then stay as it is.
    pub async fn attachment_keeps_original(&self, sha256: &[u8]) -> anyhow::Result<bool> {
        let kept = sqlx::query_scalar!(
            r#"SELECT 1 AS "kept!: i64" FROM attachments WHERE sha256 = ? AND original_size > 0"#,
            sha256
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(kept.is_some())
    }

    /// The original `uploader` kept of these bytes, for the response to their own upload.
    pub async fn original_info_of(
        &self,
        sha256: &[u8],
        uploader: UserId,
    ) -> anyhow::Result<Option<OriginalInfo>> {
        let row = sqlx::query!(
            r#"SELECT original_size AS "size!", original_filename AS "filename!"
               FROM attachments
               WHERE sha256 = ? AND original_size > 0 AND original_uploaded_by = ?"#,
            sha256,
            uploader
        )
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.and_then(|r| OriginalInfo::from_columns(r.size, r.filename)))
    }

    /// The kept original of an attachment as `reader` may have it: their own, or the one
    /// belonging to the author of a live message they can view that carries the bytes. Never
    /// another member's original that only shares the compressed bytes.
    pub async fn attachment_original_for(
        &self,
        reader: UserId,
        sha256: &[u8],
    ) -> anyhow::Result<Option<KeptOriginal>> {
        let row = sqlx::query!(
            r#"SELECT original_size AS "size!", original_content_type AS "content_type!",
                      original_filename AS "filename!",
                      original_uploaded_by AS "owner: UserId"
               FROM attachments WHERE sha256 = ? AND original_size > 0"#,
            sha256
        )
        .fetch_optional(&self.pool)
        .await?;
        let Some(row) = row else { return Ok(None) };
        let Some(owner) = row.owner else {
            return Ok(None);
        };
        if owner != reader && !self.reader_sees_message_of(reader, owner, sha256).await? {
            return Ok(None);
        }
        Ok(Some(KeptOriginal {
            size: row.size,
            content_type: row.content_type,
            filename: row.filename,
        }))
    }

    async fn reader_sees_message_of(
        &self,
        reader: UserId,
        author: UserId,
        sha256: &[u8],
    ) -> anyhow::Result<bool> {
        let channels = sqlx::query_scalar!(
            r#"SELECT DISTINCT m.channel_id AS "channel_id!: ChannelId"
               FROM message_attachments ma
               JOIN messages m ON m.id = ma.message_id
               WHERE ma.sha256 = ? AND m.author_id = ? AND m.deleted_at IS NULL"#,
            sha256,
            author
        )
        .fetch_all(&self.pool)
        .await?;
        let perms = self.permissions_in_channels(reader, &channels).await?;
        Ok(perms
            .values()
            .any(|p| p.contains(Permissions::VIEW_CHANNEL)))
    }
}
