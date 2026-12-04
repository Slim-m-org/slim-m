// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Placing a content blob and recording it, in the order a backup taken at any moment needs:
//! the new file, then its ledger entry, then the removal of the copy it replaces.

use std::io;
use std::path::PathBuf;
use std::sync::Arc;

use super::blob_ledger::{BlobLedger, LedgerChange, Placement};
use super::blob_store::{self, BlobName, OwnedName, Sealing, blocking, placement_of, remove_file};
use super::durable::{self, Name};
use super::from_hex;
use super::originals::ORIGINAL_SUFFIX;
use super::sealed_blob::{BlobKeys, Sealer, sealed_len};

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
    (kind, plain_len): (Name, u64),
    ledger: &BlobLedger,
) -> io::Result<()> {
    let name = target.name();
    let plain = target.dir.join(name.plain());
    let keyed = match keys {
        Some(keys) => Some(
            name.keyed(keys)
                .ok_or_else(|| io::Error::other("a sealed upload needs a content name"))?,
        ),
        None => None,
    };
    let expected = if keyed.is_some() {
        sealed_len(plain_len)
    } else {
        plain_len
    };
    let (checked, existing) = (temp.clone(), keyed.as_ref().map(|k| target.dir.join(k)));
    let shared = matches!(kind, Name::Shared).then(|| plain.clone());
    let shared_kept = blocking(move || {
        let kept = shared
            .is_some_and(|plain| plain.exists() || existing.as_ref().is_some_and(|k| k.exists()));
        if std::fs::metadata(&checked)?.len() == expected {
            Ok(kept)
        } else {
            Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "an upload is not the length its declared size seals to",
            ))
        }
    })
    .await?;
    if shared_kept {
        return blocking(move || remove_file(&temp)).await;
    }
    let Some(keyed) = keyed else {
        return blocking(move || durable::place(&temp, &plain, kind)).await;
    };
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

/// Seals a content blob stored plain, streaming it so a large file is never held in memory.
/// Returns the plaintext bytes sealed, or `None` when no plain copy was there to seal.
///
/// The sealed copy is written and recorded before the plain one goes, so a reader racing this
/// finds one or the other, and a backup at any moment finds the blob.
pub(super) async fn seal_existing(
    target: ContentTarget<'_>,
    keys: Arc<BlobKeys>,
    ledger: &BlobLedger,
) -> io::Result<Option<u64>> {
    let name = target.name();
    let plain = target.dir.join(name.plain());
    let keyed = name
        .keyed(&keys)
        .ok_or_else(|| io::Error::other("only a content name can be sealed"))?;
    let (dir, source) = (target.dir.clone(), plain.clone());
    let sealed = blocking(move || seal_file(&source, &dir, keyed, &keys)).await?;
    let Some((placement, plain_len)) = sealed else {
        return Ok(None);
    };
    record(ledger, &target, Some(placement)).await?;
    blocking(move || remove_file(&plain)).await?;
    Ok(Some(plain_len))
}

/// Streams `source` into a sealed temp file beside it, then places it at `keyed`.
fn seal_file(
    source: &std::path::Path,
    dir: &std::path::Path,
    keyed: String,
    keys: &BlobKeys,
) -> io::Result<Option<(Placement, u64)>> {
    use std::io::{Read, Write};
    let mut plain = match std::fs::File::open(source) {
        Ok(file) => file,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return Ok(None),
        Err(err) => return Err(err),
    };
    let temp = dir.join(format!(".tmp-{}", uuid::Uuid::now_v7()));
    let written = (|| {
        let mut out = std::io::BufWriter::new(std::fs::File::create(&temp)?);
        let mut sealer = Sealer::new(keys);
        out.write_all(sealer.header())?;
        let mut buf = vec![0u8; 1024 * 1024];
        let mut total = 0u64;
        loop {
            let n = plain.read(&mut buf)?;
            if n == 0 {
                break;
            }
            total += n as u64;
            out.write_all(&sealer.push(&buf[..n]))?;
        }
        out.write_all(&sealer.finish())?;
        out.into_inner()
            .map_err(io::IntoInnerError::into_error)?
            .sync_all()?;
        durable::place(&temp, &dir.join(&keyed), Name::Content)?;
        Ok((placement_of(dir, keyed)?, total))
    })();
    if written.is_err() {
        let _ = std::fs::remove_file(&temp);
    }
    written.map(Some)
}
