// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Attachment and profile-image bytes, each read and written through [`super::blob_store`].

use std::io;
use std::path::{Path, PathBuf};

use super::blob_ledger::{BlobLedger, LedgerChange};
use super::blob_store::{self, BlobRef, OwnedName, Sealing};
use super::content_place::{
    ContentKind, ContentTarget, remove_content, seal_existing, write_content,
};
use super::originals::{ORIGINAL_SUFFIX, SMALL_SUFFIX};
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

    /// The store of the second place, if files go there.
    pub fn second_files(&self) -> Option<&super::second_files::SecondFiles> {
        self.ledger.second_files()
    }

    /// The same store recording each sealed content blob in `ledger`.
    pub fn with_ledger(mut self, ledger: BlobLedger) -> Self {
        self.uploads.use_ledger(ledger.clone());
        self.ledger = ledger;
        self
    }

    pub(super) fn content<'a>(&self, sha256_hex: &'a str, kind: ContentKind) -> ContentTarget<'a> {
        ContentTarget {
            dir: self.attachments_dir.clone(),
            sha256_hex,
            kind,
        }
    }

    /// Which file of attachment `sha256_hex` is the attachment: what was sent, or the smaller one.
    async fn current_kind(&self, sha256_hex: &str) -> io::Result<ContentKind> {
        Ok(match self.ledger.is_stored_small(sha256_hex).await? {
            true => ContentKind::Small,
            false => ContentKind::Attachment,
        })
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
            self.current_kind(sha256_hex).await?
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
        let _guard = self.blob_guard().await;
        blob_store::blocking(move || {
            let Some(keyed) = name.borrow().keyed(&keys) else {
                return Ok(false);
            };
            if !blob_store::opens_whole(&dir.join(keyed), &keys, None) {
                return Ok(false);
            }
            let plain = dir.join(name.borrow().plain());
            let existed = plain.exists();
            blob_store::remove_file(&plain)?;
            Ok(existed)
        })
        .await
    }

    /// [`seal_stored_blob`](Self::seal_stored_blob) for a plain copy that is first checked against
    /// what the attachment's row records: `size` bytes, and for an attachment the hash in its name.
    /// A copy that fails the check is not sealed under that name; it is sealed aside (`set_aside`).
    pub async fn seal_checked_blob(
        &self,
        sha256_hex: &str,
        original: bool,
        size: u64,
    ) -> io::Result<Checked> {
        let Some(keys) = self.sealing.upload_keys() else {
            return Ok(Checked::Sealed(None));
        };
        let suffix = if original {
            ORIGINAL_SUFFIX
        } else {
            self.current_kind(sha256_hex).await?.suffix()
        };
        if !self.plain_agrees(sha256_hex, suffix, size).await? {
            return Ok(
                match self.set_aside_plain(sha256_hex, suffix, keys).await? {
                    Some(aside) => Checked::Damaged { aside },
                    None => Checked::Sealed(None),
                },
            );
        }
        Ok(Checked::Sealed(
            self.seal_stored_blob(sha256_hex, original).await?,
        ))
    }

    /// Reseals the plain copy of content `sha256_hex` with `suffix` when its sealed copy is missing
    /// or damaged, so the plain bytes are the only copy. A plain copy that is not the recorded
    /// `size`, or an attachment that does not hash to its name, is set aside instead.
    pub async fn reseal_plain_twin(
        &self,
        sha256_hex: &str,
        suffix: &str,
        size: u64,
    ) -> io::Result<Resealed> {
        let original = suffix == ORIGINAL_SUFFIX;
        Ok(
            match self.seal_checked_blob(sha256_hex, original, size).await? {
                Checked::Damaged { aside } => Resealed::Mismatch { aside },
                Checked::Sealed(Some(_)) => Resealed::Yes,
                Checked::Sealed(None) => Resealed::No,
            },
        )
    }

    /// Whether the plain copy of `sha256_hex` with `suffix` is `size` bytes and, for a file as it
    /// was sent, hashes to its name; a missing one has nothing to contradict it.
    pub(super) async fn plain_agrees(
        &self,
        sha256_hex: &str,
        suffix: &str,
        size: u64,
    ) -> io::Result<bool> {
        let dir = self.attachments_dir.clone();
        let name = OwnedName::content(sha256_hex, suffix);
        let wanted = sha256_hex.to_owned();
        blob_store::blocking(move || {
            let path = dir.join(name.borrow().plain());
            match std::fs::metadata(&path) {
                Ok(meta) if meta.is_file() && meta.len() != size => Ok(false),
                Ok(meta) if meta.is_file() && name.borrow().plain() == wanted => {
                    plain_hashes_to(&dir, &wanted)
                }
                Ok(_) => Ok(true),
                Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(true),
                Err(err) => Err(err),
            }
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
        let (dir, key, sealing) = self.profile_blob(name);
        let placed = blob_store::blocking(move || {
            let key = key.borrow();
            if !dir.join(key.plain()).is_file() {
                return Ok(None);
            }
            let bytes = blob_store::open_sync(&dir, key, &sealing)?.read_all()?;
            let stored = blob_store::write_stored_sync(&dir, key, &bytes, &sealing)?;
            blob_store::placement_of(&dir, stored).map(Some)
        })
        .await?;
        let Some(placement) = placed else {
            return Ok(false);
        };
        self.record_profile(name, placement).await?;
        Ok(true)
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
        crate::blocking::blocking(move || blob_store::remove_file(&path))
            .await
            .unwrap_or_else(|e| Err(io::Error::other(e)))
    }

    pub fn previews(&self) -> &super::preview::Previews {
        &self.previews
    }

    /// A stored attachment, to open later from a decoder. Where a leftover of what was sent still
    /// lies beside the smaller file it opens that one: the same picture, at another length.
    pub fn attachment_blob(&self, sha256_hex: &str) -> BlobRef {
        self.either(sha256_hex, "", SMALL_SUFFIX)
    }

    fn either(&self, sha256_hex: &str, first: &str, or: &str) -> BlobRef {
        let name = OwnedName::content(sha256_hex, first);
        BlobRef::new(self.attachments_dir.clone(), name, self.sealing.clone())
            .or(OwnedName::content(sha256_hex, or))
    }

    pub async fn write_attachment(&self, sha256_hex: &str, bytes: Vec<u8>) -> io::Result<()> {
        let target = self.content(sha256_hex, ContentKind::Attachment);
        write_content(target, bytes, &self.sealing, &self.ledger).await
    }

    pub async fn read_attachment(&self, sha256_hex: &str) -> io::Result<Vec<u8>> {
        self.attachment_blob(sha256_hex).read().await
    }

    /// Opens a stored attachment for streaming, with its plaintext length. An open handle keeps
    /// the file it opened even if a concurrent write or the sweep replaces the name. The file is
    /// the one its row describes, unless the row changed after the caller read it.
    pub async fn open_attachment(&self, sha256_hex: &str) -> io::Result<(AsyncBlob, u64)> {
        let blob = match self.current_kind(sha256_hex).await? {
            ContentKind::Small => self.either(sha256_hex, SMALL_SUFFIX, ""),
            _ => self.attachment_blob(sha256_hex),
        };
        let blob = blob.open().await?;
        let len = blob.len();
        Ok((blob, len))
    }

    /// Opens a stored attachment for a blocking decoder; call it on the blocking pool.
    pub fn open_attachment_sync(&self, sha256_hex: &str) -> io::Result<BlobFile> {
        self.attachment_blob(sha256_hex).open_sync()
    }

    pub async fn delete_attachment(&self, sha256_hex: &str) -> io::Result<()> {
        self.previews.delete(sha256_hex).await?;
        for kind in [ContentKind::Original, ContentKind::Small] {
            self.remove_attachment_blob(sha256_hex, kind).await?;
        }
        self.remove_attachment_blob(sha256_hex, ContentKind::Attachment)
            .await
    }

    pub(super) async fn remove_attachment_blob(
        &self,
        sha256_hex: &str,
        kind: ContentKind,
    ) -> io::Result<()> {
        remove_content(self.content(sha256_hex, kind), &self.sealing, &self.ledger).await
    }

    /// Stores `bytes` as the kept original of attachment `sha256_hex`.
    pub async fn write_original(&self, sha256_hex: &str, bytes: Vec<u8>) -> io::Result<()> {
        let target = self.content(sha256_hex, ContentKind::Original);
        write_content(target, bytes, &self.sealing, &self.ledger).await
    }

    /// Drops any kept original of attachment `sha256_hex`, such as a stray left by an upload that never finished.
    pub async fn remove_original(&self, sha256_hex: &str) -> io::Result<()> {
        self.remove_attachment_blob(sha256_hex, ContentKind::Original)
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

    pub(super) fn profile_blob(&self, key: &str) -> (PathBuf, OwnedName, Sealing) {
        (
            self.avatars_dir.clone(),
            OwnedName::named(key),
            self.sealing.clone(),
        )
    }

    /// Writes profile picture `key` and records the file it landed in, once that file is in place.
    pub(super) async fn write_profile(&self, key: &str, bytes: Vec<u8>) -> io::Result<()> {
        let picture = self.hold_profile(key.to_owned(), bytes).await?;
        let placed = self.place_picture(picture).await?;
        self.record_picture(placed).await
    }

    pub(super) async fn read_profile(&self, key: &str) -> io::Result<Vec<u8>> {
        let (dir, name, sealing) = self.profile_blob(key);
        blob_store::read(dir, name, sealing).await
    }

    pub(super) async fn delete_profile(&self, key: &str) -> io::Result<()> {
        let (dir, name, sealing) = self.profile_blob(key);
        blob_store::remove(dir, name, sealing).await?;
        self.forget_profile(key).await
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

    pub async fn write_call_tile_picture(&self, user_id: &str, bytes: Vec<u8>) -> io::Result<()> {
        self.write_profile(&call_tile_key(user_id), bytes).await
    }

    pub async fn read_call_tile_picture(&self, user_id: &str) -> io::Result<Vec<u8>> {
        self.read_profile(&call_tile_key(user_id)).await
    }

    pub async fn delete_call_tile_picture(&self, user_id: &str) -> io::Result<()> {
        self.delete_profile(&call_tile_key(user_id)).await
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

/// What [`Media::seal_checked_blob`] did.
#[derive(Debug, PartialEq, Eq)]
pub enum Checked {
    /// The plaintext bytes sealed, or `None` when sealing is off or no plain copy was there.
    Sealed(Option<u64>),
    /// The plain copy is not the recorded content; it was sealed aside as the file `aside`.
    Damaged { aside: String },
}

/// What [`Media::reseal_plain_twin`] did.
#[derive(Debug, PartialEq, Eq)]
pub enum Resealed {
    Yes,
    /// No plain copy was there, or sealing is off.
    No,
    /// The plain copy is not the recorded content; it was sealed aside as the file `aside`.
    Mismatch {
        aside: String,
    },
}

/// Whether plain attachment `sha256_hex` in `dir` hashes to its name; a missing one has nothing to
/// contradict it.
fn plain_hashes_to(dir: &Path, sha256_hex: &str) -> io::Result<bool> {
    match blob_store::placement_of(dir, BlobName::content(sha256_hex).plain()) {
        Ok(placement) => Ok(super::to_hex(&placement.stored_sha256) == sha256_hex),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(true),
        Err(err) => Err(err),
    }
}

/// A profile banner shares the avatar directory under a `banner-` prefix, which no UUID has.
pub(super) fn user_banner_key(user_id: &str) -> String {
    format!("banner-{user_id}")
}

/// The call tile's own picture, beside the banner under a prefix of its own.
pub(super) fn call_tile_key(user_id: &str) -> String {
    format!("call-tile-{user_id}")
}
