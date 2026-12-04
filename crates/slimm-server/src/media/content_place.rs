// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Placing a content blob and recording it, in the order a backup taken at any moment needs:
//! the new file, then its ledger entry, then the removal of the copy it replaces.

use std::io;
use std::path::PathBuf;

use super::blob_ledger::{BlobLedger, LedgerChange, Placement};
use super::blob_store::{self, BlobName, OwnedName, Sealing, blocking, placement_of, remove_file};
use super::durable::{self, Name};
use super::from_hex;
use super::originals::ORIGINAL_SUFFIX;
use super::sealed_blob::BlobKeys;

/// Which content blob of an attachment: the attachment itself, or the original kept beside it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum ContentKind {
    Attachment,
    Original,
}

impl ContentKind {
    pub(super) fn suffix(self) -> &'static str {
        match self {
            Self::Attachment => "",
            Self::Original => ORIGINAL_SUFFIX,
        }
    }
}

/// Content `sha256_hex` of `kind` in the attachments directory.
pub(super) struct ContentTarget<'a> {
    pub dir: PathBuf,
    pub sha256_hex: &'a str,
    pub kind: ContentKind,
}

impl ContentTarget<'_> {
    fn name(&self) -> BlobName<'_> {
        BlobName::Content {
            sha256_hex: self.sha256_hex,
            suffix: self.kind.suffix(),
        }
    }
}

/// Moves the finished file `temp`, sealed under `keys` when they are given, to its content name.
pub(super) async fn place_temp(
    temp: PathBuf,
    target: ContentTarget<'_>,
    keys: Option<&BlobKeys>,
    kind: Name,
    ledger: &BlobLedger,
) -> io::Result<()> {
    let name = target.name();
    let plain = target.dir.join(name.plain());
    let Some(keys) = keys else {
        return blocking(move || durable::place(&temp, &plain, kind)).await;
    };
    let keyed = name
        .keyed(keys)
        .ok_or_else(|| io::Error::other("a sealed upload needs a content name"))?;
    let (dir, stored) = (target.dir.clone(), keyed.clone());
    let placement = blocking(move || {
        durable::place(&temp, &dir.join(&stored), kind)?;
        placement_of(&dir, stored)
    })
    .await?;
    record(ledger, &target, Some(placement)).await?;
    blocking(move || remove_file(&plain)).await
}

/// Writes a whole content blob in the format sealing calls for, recording the change.
pub(super) async fn write_content(
    target: ContentTarget<'_>,
    bytes: Vec<u8>,
    sealing: &Sealing,
    ledger: &BlobLedger,
) -> io::Result<()> {
    let (dir, name, writing) = (
        target.dir.clone(),
        OwnedName::content(target.sha256_hex, target.kind.suffix()),
        sealing.clone(),
    );
    let (written, stale_exists) = blocking(move || {
        let written = blob_store::write_form(&dir, name.borrow(), &bytes, &writing)?;
        let stale_exists = written.stale.as_ref().is_some_and(|stale| stale.exists());
        Ok((written, stale_exists))
    })
    .await?;
    if written.placement.is_some() || stale_exists {
        record(ledger, &target, written.placement).await?;
    }
    match written.stale {
        Some(stale) => blocking(move || remove_file(&stale)).await,
        None => Ok(()),
    }
}

/// Removes both formats of a content blob, its ledger entry first.
pub(super) async fn remove_content(
    target: ContentTarget<'_>,
    sealing: &Sealing,
    ledger: &BlobLedger,
) -> io::Result<()> {
    if sealing.has_keys() {
        record(ledger, &target, None).await?;
    }
    let name = OwnedName::content(target.sha256_hex, target.kind.suffix());
    blob_store::remove(target.dir, name, sealing.clone()).await
}

async fn record(
    ledger: &BlobLedger,
    target: &ContentTarget<'_>,
    placement: Option<Placement>,
) -> io::Result<()> {
    let Some(sha256) = from_hex(target.sha256_hex) else {
        return Ok(());
    };
    let suffix = target.kind.suffix().to_owned();
    let change = match placement {
        Some(placement) => LedgerChange::Placed {
            sha256,
            suffix,
            placement,
        },
        None => LedgerChange::Removed { sha256, suffix },
    };
    ledger.record(change).await
}
