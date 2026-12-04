// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Attachment and profile-image bytes, each read and written through [`super::blob_store`].

use std::io;
use std::path::PathBuf;

use super::blob_store::{self, OwnedName, Sealing};
use super::originals::ORIGINAL_SUFFIX;
use super::{AsyncBlob, BlobFile, BlobName, Media};

const SPACE_BANNER_KEY: &str = "space-banner";
const SPACE_ICON_KEY: &str = "space-icon";

impl Media {
    /// The same store using `sealing` for every blob it reads and writes.
    pub fn with_sealing(mut self, sealing: Sealing) -> Self {
        self.sealing = sealing;
        self
    }

    pub fn sealing(&self) -> &Sealing {
        &self.sealing
    }

    pub fn previews(&self) -> &super::preview::Previews {
        &self.previews
    }

    /// The plain path of a stored attachment, for the derivers not yet reading through [`BlobFile`].
    pub fn attachment_file(&self, sha256_hex: &str) -> PathBuf {
        self.attachments_dir.join(sha256_hex)
    }

    pub async fn write_attachment(&self, sha256_hex: &str, bytes: Vec<u8>) -> io::Result<()> {
        let name = OwnedName::content(sha256_hex, "");
        blob_store::write(
            self.attachments_dir.clone(),
            name,
            bytes,
            self.sealing.clone(),
        )
        .await
    }

    pub async fn read_attachment(&self, sha256_hex: &str) -> io::Result<Vec<u8>> {
        let name = OwnedName::content(sha256_hex, "");
        blob_store::read(self.attachments_dir.clone(), name, self.sealing.clone()).await
    }

    /// Opens a stored attachment for streaming, with its plaintext length. An open handle keeps
    /// the file it opened even if a concurrent write or the sweep replaces the name.
    pub async fn open_attachment(&self, sha256_hex: &str) -> io::Result<(AsyncBlob, u64)> {
        let name = OwnedName::content(sha256_hex, "");
        let blob =
            blob_store::open(self.attachments_dir.clone(), name, self.sealing.clone()).await?;
        let len = blob.len();
        Ok((blob, len))
    }

    /// Opens a stored attachment for a blocking decoder; call it on the blocking pool.
    pub fn open_attachment_sync(&self, sha256_hex: &str) -> io::Result<BlobFile> {
        blob_store::open_sync(
            &self.attachments_dir,
            BlobName::content(sha256_hex),
            &self.sealing,
        )
    }

    pub async fn delete_attachment(&self, sha256_hex: &str) -> io::Result<()> {
        self.previews.delete(sha256_hex).await?;
        self.remove_attachment_blob(sha256_hex, ORIGINAL_SUFFIX)
            .await?;
        self.remove_attachment_blob(sha256_hex, "").await
    }

    async fn remove_attachment_blob(&self, sha256_hex: &str, suffix: &str) -> io::Result<()> {
        let name = OwnedName::content(sha256_hex, suffix);
        blob_store::remove(self.attachments_dir.clone(), name, self.sealing.clone()).await
    }

    /// Stores `bytes` as the kept original of attachment `sha256_hex`.
    pub async fn write_original(&self, sha256_hex: &str, bytes: Vec<u8>) -> io::Result<()> {
        let name = OwnedName::content(sha256_hex, ORIGINAL_SUFFIX);
        blob_store::write(
            self.attachments_dir.clone(),
            name,
            bytes,
            self.sealing.clone(),
        )
        .await
    }

    /// Opens the kept original of an attachment for streaming.
    pub async fn open_original(&self, sha256_hex: &str) -> io::Result<(AsyncBlob, u64)> {
        let name = OwnedName::content(sha256_hex, ORIGINAL_SUFFIX);
        let blob =
            blob_store::open(self.attachments_dir.clone(), name, self.sealing.clone()).await?;
        let len = blob.len();
        Ok((blob, len))
    }

    fn profile_blob(&self, key: &str) -> (PathBuf, OwnedName, Sealing) {
        (
            self.avatars_dir.clone(),
            OwnedName::named(key),
            self.sealing.clone(),
        )
    }

    async fn write_profile(&self, key: &str, bytes: Vec<u8>) -> io::Result<()> {
        let (dir, name, sealing) = self.profile_blob(key);
        blob_store::write(dir, name, bytes, sealing).await
    }

    async fn read_profile(&self, key: &str) -> io::Result<Vec<u8>> {
        let (dir, name, sealing) = self.profile_blob(key);
        blob_store::read(dir, name, sealing).await
    }

    async fn delete_profile(&self, key: &str) -> io::Result<()> {
        let (dir, name, sealing) = self.profile_blob(key);
        blob_store::remove(dir, name, sealing).await
    }

    pub async fn write_avatar(&self, user_id: &str, bytes: Vec<u8>) -> io::Result<()> {
        self.write_profile(user_id, bytes).await
    }

    pub async fn read_avatar(&self, user_id: &str) -> io::Result<Vec<u8>> {
        self.read_profile(user_id).await
    }

    pub async fn delete_avatar(&self, user_id: &str) -> io::Result<()> {
        self.delete_profile(user_id).await
    }

    pub async fn write_user_banner(&self, user_id: &str, bytes: Vec<u8>) -> io::Result<()> {
        self.write_profile(&user_banner_key(user_id), bytes).await
    }

    pub async fn read_user_banner(&self, user_id: &str) -> io::Result<Vec<u8>> {
        self.read_profile(&user_banner_key(user_id)).await
    }

    pub async fn delete_user_banner(&self, user_id: &str) -> io::Result<()> {
        self.delete_profile(&user_banner_key(user_id)).await
    }

    pub async fn write_space_banner(&self, bytes: Vec<u8>) -> io::Result<()> {
        self.write_profile(SPACE_BANNER_KEY, bytes).await
    }

    pub async fn read_space_banner(&self) -> io::Result<Vec<u8>> {
        self.read_profile(SPACE_BANNER_KEY).await
    }

    pub async fn delete_space_banner(&self) -> io::Result<()> {
        self.delete_profile(SPACE_BANNER_KEY).await
    }

    pub async fn write_space_icon(&self, bytes: Vec<u8>) -> io::Result<()> {
        self.write_profile(SPACE_ICON_KEY, bytes).await
    }

    pub async fn read_space_icon(&self) -> io::Result<Vec<u8>> {
        self.read_profile(SPACE_ICON_KEY).await
    }

    pub async fn delete_space_icon(&self) -> io::Result<()> {
        self.delete_profile(SPACE_ICON_KEY).await
    }
}

/// A profile banner shares the avatar directory under a `banner-` prefix, which no UUID has.
fn user_banner_key(user_id: &str) -> String {
    format!("banner-{user_id}")
}
