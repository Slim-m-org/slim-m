// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Where data export archives are built and kept, one file per job named by
//! the job's id.

use std::io;
use std::path::PathBuf;

use super::blob_store::{self, BlobName, OwnedName, SEALED_SUFFIX};
use super::{AsyncBlob, BlobWriter, Media};

/// A finished archive is `<id>.tar`, an unfinished one `<id>.tar.part`, and the
/// scratch sections of a running job live in `<id>.work/`.
pub const ARCHIVE_SUFFIX: &str = ".tar";
const PART_SUFFIX: &str = ".tar.part";
const WORK_SUFFIX: &str = ".work";

impl Media {
    /// The most disk finished and running archives may take together: twice the
    /// operator's attachment ceiling (an archive copies the files), else a default.
    pub fn export_ceiling_bytes(&self) -> u64 {
        self.max_total_attachment_bytes()
            .map_or(crate::store::DEFAULT_EXPORT_CEILING_BYTES, |c| {
                c.saturating_mul(2)
            })
    }

    /// The plain path of job `id`'s finished archive.
    pub fn export_archive_path(&self, id: &str) -> PathBuf {
        self.exports_dir.join(format!("{id}{ARCHIVE_SUFFIX}"))
    }

    /// Whether job `id` has a finished archive, in either format.
    pub fn has_export_archive(&self, id: &str) -> bool {
        let path = self.export_archive_path(id);
        path.exists() || PathBuf::from(format!("{}{SEALED_SUFFIX}", path.display())).exists()
    }

    /// Starts writing job `id`'s archive under its unfinished name.
    pub fn create_export_part(&self, id: &str) -> io::Result<BlobWriter> {
        let name = format!("{id}{PART_SUFFIX}");
        BlobWriter::create(&self.exports_dir, BlobName::Named(&name), &self.sealing)
    }

    /// Gives job `id`'s written archive its finished name.
    pub async fn finish_export_part(&self, id: &str) -> io::Result<()> {
        let part = OwnedName::named(&format!("{id}{PART_SUFFIX}"));
        let archive = OwnedName::named(&format!("{id}{ARCHIVE_SUFFIX}"));
        blob_store::rename(
            self.exports_dir.clone(),
            part,
            archive,
            self.sealing.clone(),
        )
        .await
    }

    /// Starts writing a scratch section `name` in job `id`'s work directory.
    pub fn create_export_section(&self, id: &str, name: &str) -> io::Result<BlobWriter> {
        BlobWriter::create(
            &self.export_work_dir(id),
            BlobName::Named(name),
            &self.sealing,
        )
    }

    /// Writes a whole scratch section.
    pub async fn write_export_section(
        &self,
        id: &str,
        name: &str,
        bytes: Vec<u8>,
    ) -> io::Result<()> {
        let dir = self.export_work_dir(id);
        blob_store::write(dir, OwnedName::named(name), bytes, self.sealing.clone()).await
    }

    /// Opens a scratch section for reading back into the archive.
    pub async fn open_export_section(&self, id: &str, name: &str) -> io::Result<AsyncBlob> {
        let dir = self.export_work_dir(id);
        blob_store::open(dir, OwnedName::named(name), self.sealing.clone()).await
    }

    pub async fn remove_export_section(&self, id: &str, name: &str) -> io::Result<()> {
        let dir = self.export_work_dir(id);
        blob_store::remove(dir, OwnedName::named(name), self.sealing.clone()).await
    }

    pub fn export_work_dir(&self, id: &str) -> PathBuf {
        self.exports_dir.join(format!("{id}{WORK_SUFFIX}"))
    }

    /// Opens a finished archive for streaming, with its length.
    pub async fn open_export(&self, id: &str) -> io::Result<(AsyncBlob, u64)> {
        let name = OwnedName::named(&format!("{id}{ARCHIVE_SUFFIX}"));
        let blob = blob_store::open(self.exports_dir.clone(), name, self.sealing.clone()).await?;
        let len = blob.len();
        Ok((blob, len))
    }

    /// The job ids that have anything on disk, finished or not.
    pub async fn export_ids_on_disk(&self) -> io::Result<Vec<String>> {
        let mut ids = Vec::new();
        let mut entries = tokio::fs::read_dir(&self.exports_dir).await?;
        while let Some(entry) = entries.next_entry().await? {
            let name = entry.file_name().to_string_lossy().into_owned();
            let name = name.strip_suffix(SEALED_SUFFIX).unwrap_or(&name);
            let id = name
                .strip_suffix(PART_SUFFIX)
                .or_else(|| name.strip_suffix(ARCHIVE_SUFFIX))
                .or_else(|| name.strip_suffix(WORK_SUFFIX));
            if let Some(id) = id {
                ids.push(id.to_owned());
            }
        }
        ids.sort();
        ids.dedup();
        Ok(ids)
    }

    /// Removes every file a job left; a missing file is not an error.
    pub async fn remove_export(&self, id: &str) -> io::Result<()> {
        for suffix in [ARCHIVE_SUFFIX, PART_SUFFIX] {
            let name = OwnedName::named(&format!("{id}{suffix}"));
            blob_store::remove(self.exports_dir.clone(), name, self.sealing.clone()).await?;
        }
        self.remove_export_work(id).await
    }

    /// Removes a job's scratch sections, keeping any archive.
    pub async fn remove_export_work(&self, id: &str) -> io::Result<()> {
        match tokio::fs::remove_dir_all(self.export_work_dir(id)).await {
            Err(err) if err.kind() != io::ErrorKind::NotFound => Err(err),
            _ => Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use tokio::io::AsyncWriteExt;

    use super::*;
    use crate::media::durable::SYNCED;

    #[tokio::test]
    async fn an_archive_is_on_the_disk_before_it_counts_as_finished() {
        let media = Media::for_tests();
        let mut part = media.create_export_part("job").unwrap();
        part.write_all(b"archive").await.unwrap();
        part.shutdown().await.unwrap();
        media.finish_export_part("job").await.unwrap();

        assert!(media.has_export_archive("job"));
        let synced = SYNCED.lock().unwrap();
        let at = |path: PathBuf| synced.iter().position(|one| *one == path);
        let bytes = at(media.exports_dir.join("job.tar.part")).expect("its bytes");
        let name = at(media.exports_dir.clone()).expect("its name");
        assert!(bytes < name);
    }
}
