// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An attachment as it was sent and the smaller file for it, each read to its end, to find out
//! which of them is really there (decision 0180).

use std::io::{self, Read};

use sha2::{Digest, Sha256};

use super::blob_ledger::LedgerChange;
use super::blob_store::{BlobRef, blocking, placement_of};
use super::content_place::ContentKind;
use super::{Media, OwnedName, from_hex, sniff_content_type};

/// What ends a smaller file, by its type: the mark of a JPEG, the last chunk of a PNG, and the
/// empty box that the video transcoder puts there.
const JPEG_END: &[u8] = &[0xFF, 0xD9];
const PNG_END: &[u8] = b"IEND\xAE\x42\x60\x82";
const MP4_END: &[u8] = b"slim-end";
const HEAD_BYTES: usize = 256;

/// A file that opens and reads to its end.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct StoredForm {
    pub(crate) size: i64,
    pub(crate) sha256: Vec<u8>,
    pub(crate) content_type: Option<&'static str>,
    /// A smaller file ends as its kind does, so a cut one is told by its last bytes.
    pub(crate) has_end: bool,
}

impl Media {
    /// Reads attachment `sha256_hex` as it was sent, or its smaller file; `None` when that is
    /// missing or damaged. Any other trouble is an error, so that nobody takes it for missing.
    pub(crate) async fn stored_form(
        &self,
        sha256_hex: &str,
        is_small: bool,
    ) -> io::Result<Option<StoredForm>> {
        let name = OwnedName::content(sha256_hex, form(is_small).suffix());
        let blob = BlobRef::new(self.attachments_dir.clone(), name, self.sealing.clone());
        blocking(move || match read(&blob) {
            Ok(form) => Ok(Some(form)),
            Err(err) => match err.kind() {
                io::ErrorKind::NotFound
                | io::ErrorKind::InvalidData
                | io::ErrorKind::UnexpectedEof => Ok(None),
                _ => Err(err),
            },
        })
        .await
    }

    /// Records a sealed file that its row did not name before, and forgets the one it named, which
    /// is gone. The caller holds the blob guard.
    pub(crate) async fn record_form(&self, sha256_hex: &str, is_small: bool) -> io::Result<()> {
        let (Some(sha256), Some(keys)) = (from_hex(sha256_hex), self.sealing.keys()) else {
            return Ok(());
        };
        let keyed = |is_small| {
            let name = OwnedName::content(sha256_hex, form(is_small).suffix());
            name.borrow().keyed(keys)
        };
        let (here, gone) = (keyed(is_small), keyed(!is_small));
        let dir = self.attachments_dir.clone();
        let (placement, is_gone) = blocking(move || {
            let here = here.filter(|name| dir.join(name).exists());
            let placement = here.map(|name| placement_of(&dir, name)).transpose()?;
            Ok((placement, gone.is_some_and(|name| !dir.join(name).exists())))
        })
        .await?;
        if let Some(placement) = placement {
            let stored_name = placement.stored_name.clone();
            let change = LedgerChange::Placed {
                sha256: sha256.clone(),
                suffix: form(is_small).suffix().to_owned(),
                placement,
            };
            self.ledger.record(change).await?;
            self.ledger.placed(&stored_name);
        }
        if is_gone {
            let suffix = form(!is_small).suffix().to_owned();
            let change = LedgerChange::Removed { sha256, suffix };
            self.ledger.record(change).await?;
        }
        Ok(())
    }
}

fn form(is_small: bool) -> ContentKind {
    match is_small {
        true => ContentKind::Small,
        false => ContentKind::Attachment,
    }
}

fn read(blob: &BlobRef) -> io::Result<StoredForm> {
    let mut file = blob.open_sync()?;
    let mut hasher = Sha256::new();
    let (mut size, mut head, mut tail) = (0, Vec::new(), Vec::new());
    let mut buffer = vec![0; 64 * 1024];
    loop {
        let bytes = match file.read(&mut buffer)? {
            0 => break,
            read => &buffer[..read],
        };
        hasher.update(bytes);
        size += bytes.len() as i64;
        head.extend(bytes.iter().take(HEAD_BYTES - head.len()));
        tail.extend_from_slice(&bytes[bytes.len().saturating_sub(PNG_END.len())..]);
        tail.drain(..tail.len().saturating_sub(PNG_END.len()));
    }
    let content_type = sniff_content_type(&head);
    Ok(StoredForm {
        size,
        sha256: hasher.finalize().to_vec(),
        has_end: match content_type {
            Some("image/jpeg") => tail.ends_with(JPEG_END),
            Some("image/png") => tail == PNG_END,
            Some("video/mp4") => tail == MP4_END,
            _ => false,
        },
        content_type,
    })
}
