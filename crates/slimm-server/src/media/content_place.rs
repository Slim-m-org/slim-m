// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Placing a content blob and recording it, in the order a backup taken at any moment needs:
//! the new file, then its ledger entry, then the removal of the copy it replaces.
//!
//! A content name always stands for the same plaintext, so a write of content already stored
//! keeps the stored copy while it still holds the content (see [`super::stored_copy`]). Sealing
//! it again would change its bytes under the same name and ledger row, which strands every
//! backup snapshot taken before. Only a missing or damaged copy is replaced, and a write that
//! does not seal never puts plaintext beside a sealed copy that holds the content.

use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use super::blob_ledger::{BlobLedger, LedgerChange, Placement};
use super::blob_store::{self, BlobName, OwnedName, Sealing, blocking, placement_at, remove_file};
use super::durable::{self, Name, Settling};
use super::from_hex;
use super::originals::{ORIGINAL_SUFFIX, SMALL_SUFFIX};
use super::sealed_blob::{self, BlobKeys, Sealer, sealed_len};
use super::stored_copy::{Existing, Stored};

/// Which content blob of an attachment: the file as it was sent, the original kept beside a
/// compressed one, or the smaller file that took the place of what was sent.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum ContentKind {
    Attachment,
    Original,
    Small,
}

impl ContentKind {
    pub(super) fn suffix(self) -> &'static str {
        match self {
            Self::Attachment => "",
            Self::Original => ORIGINAL_SUFFIX,
            Self::Small => SMALL_SUFFIX,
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

    /// The sha256 a content-addressed blob's plaintext hashes to; the other two have none.
    fn plaintext_sha256(&self) -> Option<[u8; 32]> {
        match self.kind {
            ContentKind::Attachment => from_hex(self.sha256_hex)?.try_into().ok(),
            ContentKind::Original | ContentKind::Small => None,
        }
    }
}

/// A finished copy of a content blob in a temp file beside its final name.
struct Fresh {
    temp: PathBuf,
    /// The keys it is sealed under, or `None` for a plain copy.
    keys: Option<Arc<BlobKeys>>,
    /// Its placement when already hashed, so settling it does not read the file again.
    placement: Option<Placement>,
}

/// A finished copy checked and hashed ahead of the blob guard, so only the placing is under it.
pub(super) struct Prepared {
    fresh: Fresh,
    dir: PathBuf,
    sha256_hex: String,
    content: ContentKind,
    kind: Name,
}

/// Checks the finished file `temp` and hashes it when sealed, which a large file makes slow.
pub(super) async fn prepare_temp(
    temp: PathBuf,
    target: &ContentTarget<'_>,
    keys: Option<&BlobKeys>,
    (kind, plain_len): (Name, u64),
) -> io::Result<Prepared> {
    let keyed = match keys {
        Some(keys) => Some(
            target
                .name()
                .keyed(keys)
                .ok_or_else(|| io::Error::other("a sealed upload needs a content name"))?,
        ),
        None => None,
    };
    let expected = if keys.is_some() {
        sealed_len(plain_len)
    } else {
        plain_len
    };
    let checked = temp.clone();
    blocking(move || {
        if std::fs::metadata(&checked)?.len() == expected {
            Ok(())
        } else {
            Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "an upload is not the length its declared size seals to",
            ))
        }
    })
    .await?;
    let hashed = temp.clone();
    let placement = match keyed {
        Some(name) => Some(blocking(move || placement_at(&hashed, name)).await?),
        None => None,
    };
    Ok(Prepared {
        fresh: Fresh {
            temp,
            keys: keys.cloned().map(Arc::new),
            placement,
        },
        dir: target.dir.clone(),
        sha256_hex: target.sha256_hex.to_owned(),
        content: target.kind,
        kind,
    })
}

/// Settles a copy [`prepare_temp`] made ready, under the guard that serializes placing.
pub(super) async fn place_prepared(
    prepared: Prepared,
    settling: Settling,
    ledger: &BlobLedger,
) -> io::Result<()> {
    let Prepared {
        fresh,
        dir,
        sha256_hex,
        content,
        kind,
    } = prepared;
    let target = ContentTarget {
        dir,
        sha256_hex: &sha256_hex,
        kind: content,
    };
    let naming = fresh.keys.clone();
    settle(fresh, &target, naming, (kind, settling), ledger).await
}

impl Prepared {
    /// Has the finished copy on disk, before anything waits for its name.
    pub(super) async fn sync(&self) -> io::Result<()> {
        let temp = self.fresh.temp.clone();
        blocking(move || durable::sync_file(&temp)).await
    }
}

/// Writes a whole content blob in the format sealing calls for, recording the change.
pub(super) async fn write_content(
    target: ContentTarget<'_>,
    bytes: Vec<u8>,
    sealing: &Sealing,
    ledger: &BlobLedger,
) -> io::Result<()> {
    let keys = sealing.upload_keys();
    let (dir, sealer) = (target.dir.clone(), keys.clone());
    let temp = blocking(move || match &sealer {
        Some(keys) => durable::write_temp(&dir, &sealed_blob::seal(keys, &bytes)),
        None => durable::write_temp(&dir, &bytes),
    })
    .await?;
    let fresh = Fresh {
        temp: temp.clone(),
        keys,
        placement: None,
    };
    let kind = match target.kind {
        ContentKind::Attachment | ContentKind::Small => Name::Content,
        ContentKind::Original => Name::Shared,
    };
    let settled = settle(
        fresh,
        &target,
        sealing.keys_arc(),
        (kind, Settling::Alone),
        ledger,
    )
    .await;
    if settled.is_err() {
        let _ = blocking(move || remove_file(&temp)).await;
    }
    settled
}

/// Puts `fresh` in place of what is stored under `target`, or drops it when the stored copy still
/// holds the content. `naming` are the keys that name sealed copies, whether or not `fresh` is
/// sealed; without them only the ledger row can tell that a sealed copy exists.
async fn settle(
    fresh: Fresh,
    target: &ContentTarget<'_>,
    naming: Option<Arc<BlobKeys>>,
    way: (Name, Settling),
    ledger: &BlobLedger,
) -> io::Result<()> {
    // The same bytes sent again are the same file, whose smaller one stays.
    if target.kind == ContentKind::Attachment && ledger.is_stored_small(target.sha256_hex).await? {
        return blocking(move || remove_file(&fresh.temp)).await;
    }
    settle_here(fresh, target, naming, way, ledger).await?;
    // Also when nothing was written: the one who placed it may have been refused.
    if ledger.second_files().is_some()
        && let Some(placement) = recorded(ledger, target).await?
    {
        ledger.placed(&placement.stored_name);
    }
    Ok(())
}

async fn settle_here(
    fresh: Fresh,
    target: &ContentTarget<'_>,
    naming: Option<Arc<BlobKeys>>,
    (kind, settling): (Name, Settling),
    ledger: &BlobLedger,
) -> io::Result<()> {
    let row = recorded(ledger, target).await?;
    let name = target.name();
    let dir = target.dir.clone();
    let plain = dir.join(name.plain());
    let keyed = naming.as_deref().and_then(|keys| name.keyed(keys));
    let existing = Existing {
        dir: dir.clone(),
        row: row.clone(),
        keyed: keyed.clone(),
        keys: naming,
        sha256: target.plaintext_sha256(),
    };
    let copies = [
        Some(plain.clone()),
        keyed.as_ref().map(|name| dir.join(name)),
    ];
    let is_first = row.is_none();
    let shared_plain = matches!(kind, Name::Shared).then(|| plain.clone());
    let (stored, has_copy) = blocking(move || {
        let has_copy = copies.iter().flatten().any(|copy| copy.exists());
        if shared_plain.is_some_and(|plain| plain.exists()) {
            let kept = Stored::Keep {
                record: None,
                named_here: false,
            };
            return Ok((kept, has_copy));
        }
        Ok((existing.judge()?, has_copy))
    })
    .await?;
    // Another copy goes after this one, so then the name has to be on disk before that.
    let is_only_named = settling == Settling::Together && is_first && !has_copy;
    match (stored, fresh.keys, keyed) {
        (Stored::Keep { record, named_here }, _, _) => {
            blocking(move || remove_file(&fresh.temp)).await?;
            if let Some(placement) = record {
                put(ledger, target, row.as_ref(), placement).await?;
            }
            if named_here {
                blocking(move || remove_file(&plain)).await?;
            }
            Ok(())
        }
        (Stored::Replace, Some(_), Some(keyed)) => {
            let placement = match fresh.placement {
                Some(placement) => placement,
                None => {
                    let (temp, stored_name) = (fresh.temp.clone(), keyed.clone());
                    blocking(move || placement_at(&temp, stored_name)).await?
                }
            };
            let (temp, dest) = (fresh.temp, dir.join(keyed));
            // A row being replaced goes first, so a crash leaves it over a file that never opened.
            if row.is_some() {
                put(ledger, target, row.as_ref(), placement).await?;
                blocking(move || durable::replace(&temp, &dest)).await?;
            } else {
                blocking(move || match is_only_named {
                    true => durable::name_only(&temp, &dest),
                    false => durable::replace(&temp, &dest),
                })
                .await?;
                put(ledger, target, None, placement).await?;
            }
            blocking(move || remove_file(&plain)).await
        }
        (Stored::Replace, Some(_), None) => {
            Err(io::Error::other("a sealed blob needs a content name"))
        }
        (Stored::Replace, None, keyed) => {
            let temp = fresh.temp;
            let into = plain.clone();
            blocking(move || match is_only_named {
                true => durable::name_only(&temp, &into),
                false => durable::place(&temp, &into, kind),
            })
            .await?;
            if row.is_some() {
                record(ledger, target, None).await?;
            }
            let stale: Vec<PathBuf> = row
                .map(|row| row.stored_name)
                .into_iter()
                .chain(keyed)
                .map(|stale| dir.join(stale))
                .collect();
            blocking(move || stale.iter().try_for_each(|stale| remove_file(stale))).await
        }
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

async fn recorded(
    ledger: &BlobLedger,
    target: &ContentTarget<'_>,
) -> io::Result<Option<Placement>> {
    let Some(sha256) = from_hex(target.sha256_hex) else {
        return Ok(None);
    };
    ledger
        .recorded(sha256, target.kind.suffix().to_owned())
        .await
}

/// Records `placement`, first dropping a row that names another file, which the store never
/// re-points.
async fn put(
    ledger: &BlobLedger,
    target: &ContentTarget<'_>,
    row: Option<&Placement>,
    placement: Placement,
) -> io::Result<()> {
    if row.is_some_and(|row| row.stored_name != placement.stored_name) {
        record(ledger, target, None).await?;
    }
    record(ledger, target, Some(placement)).await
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
/// finds one or the other, and a backup at any moment finds the blob. It is put in place under
/// `placing`, the lock every other content write holds, so the two never settle one name at once.
/// The copy is hashed before that lock is taken, since a large file makes the hash slow.
pub(super) async fn seal_existing(
    target: ContentTarget<'_>,
    keys: Arc<BlobKeys>,
    ledger: &BlobLedger,
    placing: &tokio::sync::Mutex<()>,
) -> io::Result<Option<u64>> {
    let keyed = target
        .name()
        .keyed(&keys)
        .ok_or_else(|| io::Error::other("only a content name can be sealed"))?;
    let plain = target.dir.join(target.name().plain());
    let (dir, sealer) = (target.dir.clone(), keys.clone());
    let sealed = blocking(move || seal_file(&plain, &dir, &sealer)).await?;
    let Some((temp, plain_len)) = sealed else {
        return Ok(None);
    };
    let hashed = temp.clone();
    let settled = async {
        let placement = blocking(move || placement_at(&hashed, keyed)).await?;
        let fresh = Fresh {
            temp: temp.clone(),
            keys: Some(keys.clone()),
            placement: Some(placement),
        };
        let _placing = placing.lock().await;
        settle(
            fresh,
            &target,
            Some(keys),
            (Name::Content, Settling::Alone),
            ledger,
        )
        .await
    }
    .await;
    if let Err(err) = settled {
        let _ = blocking(move || remove_file(&temp)).await;
        return Err(err);
    }
    Ok(Some(plain_len))
}

/// Streams `source` into a sealed temp file beside it; `None` when there is no `source`.
pub(super) fn seal_file(
    source: &Path,
    dir: &Path,
    keys: &BlobKeys,
) -> io::Result<Option<(PathBuf, u64)>> {
    match std::fs::File::open(source) {
        Ok(mut plain) => seal_from(&mut plain, dir, keys).map(Some),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err),
    }
}

/// Streams `plain` into a sealed temp file in `dir`; the file and the plaintext bytes in it.
pub(super) fn seal_from(
    plain: &mut dyn io::Read,
    dir: &Path,
    keys: &BlobKeys,
) -> io::Result<(PathBuf, u64)> {
    use std::io::Write;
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
        Ok(total)
    })();
    match written {
        Ok(total) => Ok((temp, total)),
        Err(err) => {
            let _ = std::fs::remove_file(&temp);
            Err(err)
        }
    }
}

#[cfg(test)]
#[path = "content_place/tests.rs"]
mod tests;
