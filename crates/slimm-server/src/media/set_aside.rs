// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A plain copy the seal sweep finds is not the content its name says (the wrong size, or bytes
//! that do not hash to the name) is never sealed or served as that content. Its bytes are kept for
//! the operator, sealed like any blob under the content's keyed name with [`DAMAGED_SUFFIX`]
//! appended, and the plain copy goes, so no plaintext of it stays under the media root and its name
//! does not say which content it was. Nothing reads it, no backup copies it, since no row names it,
//! and the orphan sweep leaves it: the operator inspects it with `slimm-server open-damaged` and
//! removes it by hand (docs/OPERATING.md, Sealing attachments at rest).

use std::io;
use std::sync::Arc;

use super::Media;
use super::blob_store::{self, BlobName, remove_file};
use super::content_place::seal_file;
use super::durable;
use super::sealed_blob::BlobKeys;

/// Appended to the keyed name of the content a set-aside copy was found under.
pub const DAMAGED_SUFFIX: &str = ".damaged";

impl Media {
    /// Seals the plain copy of content `sha256_hex` with `suffix` aside under `keys` and removes it;
    /// returns the file it now is, or `None` when there was no plain copy left.
    pub(super) async fn set_aside_plain(
        &self,
        sha256_hex: &str,
        suffix: &str,
        keys: Arc<BlobKeys>,
    ) -> io::Result<Option<String>> {
        let name = BlobName::Content { sha256_hex, suffix };
        let keyed = name
            .keyed(&keys)
            .ok_or_else(|| io::Error::other("only a content blob is set aside"))?;
        let aside = format!("{keyed}{DAMAGED_SUFFIX}");
        let (plain, aside_path) = (
            self.attachments_dir.join(name.plain()),
            self.attachments_dir.join(&aside),
        );
        let dir = self.attachments_dir.clone();
        let _guard = self.blob_guard().await;
        blob_store::blocking(move || {
            let Some((temp, _)) = seal_file(&plain, &dir, &keys)? else {
                return Ok(None);
            };
            if let Err(err) = durable::replace(&temp, &aside_path) {
                let _ = remove_file(&temp);
                return Err(err);
            }
            remove_file(&plain)?;
            Ok(Some(aside))
        })
        .await
    }
}
