// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The sizes of stored videos, which belong to the bytes and not to a message. See migration 0465.

use anyhow::Context;

use super::Store;
use crate::media::VideoSize;

/// A stored video nobody has looked into yet.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UnmeasuredVideo {
    /// Its place in the table, for the next look to go on from.
    pub place: i64,
    pub sha256: Vec<u8>,
}

/// The size of a joined row, whose columns are both empty when it is not known.
pub(super) fn from_columns(width: Option<i64>, height: Option<i64>) -> Option<VideoSize> {
    Some(VideoSize {
        width: u32::try_from(width?).ok()?,
        height: u32::try_from(height?).ok()?,
    })
}

/// Writes down what a video's header said, also that it did not say. A no-op when the blob is gone
/// meanwhile.
pub(super) async fn insert_video_size(
    into: impl sqlx::SqliteExecutor<'_>,
    sha256: &[u8],
    size: Option<VideoSize>,
) -> anyhow::Result<()> {
    let (width, height) = size.map(|size| (size.width, size.height)).unzip();
    sqlx::query!(
        "INSERT INTO attachment_video_sizes (sha256, width, height)
             SELECT ?, ?, ? WHERE EXISTS (SELECT 1 FROM attachments WHERE sha256 = ?)
             ON CONFLICT (sha256) DO UPDATE SET width = excluded.width, height = excluded.height",
        sha256,
        width,
        height,
        sha256
    )
    .execute(into)
    .await
    .context("record a video's size")?;
    Ok(())
}

impl Store {
    pub async fn record_video_size(
        &self,
        sha256: &[u8],
        size: Option<VideoSize>,
    ) -> anyhow::Result<()> {
        insert_video_size(&self.writer, sha256, size).await
    }

    /// The next stored videos without a row, newest first, of those placed before `before`.
    pub async fn unmeasured_videos(
        &self,
        before: i64,
        limit: i64,
    ) -> anyhow::Result<Vec<UnmeasuredVideo>> {
        let rows = sqlx::query!(
            r#"SELECT a.rowid AS "place!: i64", a.sha256 AS "sha256!: Vec<u8>"
               FROM attachments a
               WHERE a.rowid < ? AND a.content_type LIKE 'video/%'
                 AND NOT EXISTS (SELECT 1 FROM attachment_video_sizes s WHERE s.sha256 = a.sha256)
               ORDER BY a.rowid DESC LIMIT ?"#,
            before,
            limit
        )
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .into_iter()
            .map(|row| UnmeasuredVideo {
                place: row.place,
                sha256: row.sha256,
            })
            .collect())
    }
}
