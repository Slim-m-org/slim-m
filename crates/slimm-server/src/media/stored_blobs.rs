// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Attachment and profile-image bytes, each read and written through [`super::blob_store`].

use std::io;
use std::path::PathBuf;

use super::blob_ledger::{BlobLedger, LedgerChange};
use super::blob_store::{self, BlobRef, OwnedName, Sealing};
use super::content_place::{
    ContentKind, ContentTarget, remove_content, seal_existing, write_content,
};
use super::originals::ORIGINAL_SUFFIX;
use super::{AsyncBlob, BlobFile, BlobName, Media};

const SPACE_BANNER_KEY: &str = "space-banner";
const SPACE_ICON_KEY: &str = "space-icon";

impl Media {
    /// The same store using `sealing` for every blob it reads and writes.
    pub fn with_sealing(mut self, sealing: Sealing) -> Self {
        self.previews.use_sealing(sealing.clone());
        self.uploads.use_sealing(sealing.clone());
        self.sealing = sealing;
        self
    }

    pub fn sealing(&self) -> &Sealing {
        &self.sealing
    }

    /// The same store recording each sealed content blob in `ledger`.
    pub fn with_ledger(mut self, ledger: BlobLedger) -> Self {
        self.uploads.use_ledger(ledger.clone());
        self.ledger = ledger;
        self
    }

    fn content<'a>(&self, sha256_hex: &'a str, kind: ContentKind) -> ContentTarget<'a> {
        ContentTarget {
            dir: self.attachments_dir.clone(),
            sha256_hex,
            kind,
        }
    }

    /// Seals attachment `sha256_hex`, or its kept original, where it is still stored plain.
    /// Returns the plaintext bytes sealed; `None` when sealing is off or no plain copy was there.
    pub async fn seal_stored_blob(
        &self,
        sha256_hex: &str,
        original: bool,
    ) -> io::Result<Option<u64>> {
        let Some(keys) = self.sealing.upload_keys() else {
            return Ok(None);
        };
        let kind = if original {
            ContentKind::Original
        } else {
            ContentKind::Attachment
        };
        let target = self.content(sha256_hex, kind);
        seal_existing(target, keys, &self.ledger, &self.blobs).await
    }

    /// Removes the plain copy of content `sha256_hex` with `suffix` when its sealed copy opens end
    /// to end under the current keys; whether it did.
    pub async fn remove_plain_duplicate(&self, sha256_hex: &str, suffix: &str) -> io::Result<bool> {
        let Some(keys) = self.sealing.keys_arc() else {
            return Ok(false);
        };
        let name = OwnedName::content(sha256_hex, suffix);
        let dir = self.attachments_dir.clone();
        let sealing = self.sealing.clone();
        let verified = blob_store::blocking({
            let (dir, name) = (dir.clone(), name.clone());
            move || {
                let Some(keyed) = name.borrow().keyed(&keys) else {
                    return Ok(false);
                };
                if !dir.join(keyed).is_file() {
                    return Ok(false);
                }
                let mut sealed = blob_store::open_sync(&dir, name.borrow(), &sealing)?;
                io::copy(&mut sealed, &mut io::sink())?;
                Ok(true)
            }
        })
        .await?;
        if !verified {
            return Ok(false);
        }
        let plain = dir.join(name.borrow().plain());
        let _guard = self.blob_guard().await;
        blob_store::blocking(move || {
            let existed = plain.exists();
            blob_store::remove_file(&plain)?;
            Ok(existed)
        })
        .await
    }

    /// Seals profile picture file `name` where it is still stored plain; whether it did.
    pub async fn seal_profile_file(&self, name: &str) -> io::Result<bool> {
        if self.sealing.upload_keys().is_none()
            || name.starts_with('.')
            || name.contains('/')
            || name.ends_with(blob_store::SEALED_SUFFIX)
        {
            return Ok(false);
        }
        let (dir, name, sealing) = self.profile_blob(name);
        blob_store::blocking(move || {
            let name = name.borrow();
            if !dir.join(name.plain()).is_file() {
                return Ok(false);
            }
            let bytes = blob_store::open_sync(&dir, name, &sealing)?.read_all()?;
            blob_store::write_sync(&dir, name, &bytes, &sealing)?;
            Ok(true)
        })
        .await
    }

    /// The sealed file name of attachment `sha256_hex`, or `None` without blob keys.
    pub fn sealed_name(&self, sha256_hex: &str) -> Option<String> {
        BlobName::content(sha256_hex).keyed(self.sealing.keys()?)
    }

    /// Removes one file in the attachments directory by its exact name, for the leak scan.
    pub async fn remove_attachment_file(&self, name: &str) -> io::Result<()> {
        if name.contains('/') || name.starts_with('.') {
            return Err(io::Error::other("not an attachment file name"));
        }
        let stored_name = name.to_owned();
        self.ledger
            .record(LedgerChange::RemovedStored { stored_name })
            .await?;
        let path = self.attachments_dir.join(name);
        tokio::task::spawn_blocking(move || blob_store::remove_file(&path))
            .await
            .unwrap_or_else(|e| Err(io::Error::other(e)))
    }

    pub fn previews(&self) -> &super::preview::Previews {
        &self.previews
    }

    /// A stored attachment, to open later from a decoder or a response.
    pub fn attachment_blob(&self, sha256_hex: &str) -> BlobRef {
        let name = OwnedName::content(sha256_hex, "");
        BlobRef::new(self.attachments_dir.clone(), name, self.sealing.clone())
    }

    pub async fn write_attachment(&self, sha256_hex: &str, bytes: Vec<u8>) -> io::Result<()> {
        let target = self.content(sha256_hex, ContentKind::Attachment);
        write_content(target, bytes, &self.sealing, &self.ledger).await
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
        self.remove_attachment_blob(sha256_hex, ContentKind::Original)
            .await?;
        self.remove_attachment_blob(sha256_hex, ContentKind::Attachment)
            .await
    }

    async fn remove_attachment_blob(&self, sha256_hex: &str, kind: ContentKind) -> io::Result<()> {
        remove_content(self.content(sha256_hex, kind), &self.sealing, &self.ledger).await
    }

    /// Stores `bytes` as the kept original of attachment `sha256_hex`.
    pub async fn write_original(&self, sha256_hex: &str, bytes: Vec<u8>) -> io::Result<()> {
        let target = self.content(sha256_hex, ContentKind::Original);
        write_content(target, bytes, &self.sealing, &self.ledger).await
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

    pub(super) async fn write_profile(&self, key: &str, bytes: Vec<u8>) -> io::Result<()> {
        let (dir, name, sealing) = self.profile_blob(key);
        blob_store::write(dir, name, bytes, sealing).await
    }

    pub(super) async fn read_profile(&self, key: &str) -> io::Result<Vec<u8>> {
        let (dir, name, sealing) = self.profile_blob(key);
        blob_store::read(dir, name, sealing).await
    }

    pub(super) async fn delete_profile(&self, key: &str) -> io::Result<()> {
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
