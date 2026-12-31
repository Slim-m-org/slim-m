// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one place blob bytes under the media root are opened, written and removed.
//!
//! A blob lives under one of two names: the plain name (a sha256, maybe with a suffix) holding
//! plaintext, or a keyed name holding `slim-m blob v1`. The name decides the format, never the
//! bytes, so an uploaded file that happens to start with the blob magic is still read as plain.

use std::fmt;
use std::fs::File;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};

use sha2::{Digest, Sha256};

use super::blob_io::{AsyncBlob, BlobFile};
use super::blob_ledger::Placement;
use super::durable;
use super::names::from_hex;
use super::sealed_blob::{self, BlobKeys};
use super::second_files::SecondFiles;

/// Appended to a fixed name for its sealed copy.
pub const SEALED_SUFFIX: &str = ".sealed";

/// The keys that open sealed blobs, and whether new writes seal.
///
/// Reads resolve keyed names whenever keys are present, so turning sealing off never strands a
/// blob that was sealed while it was on.
#[derive(Clone, Default)]
pub struct Sealing {
    keys: Option<Arc<BlobKeys>>,
    enabled: Arc<AtomicBool>,
    /// The operator asked for sealing (`SLIMM_BLOB_SEALING`), whether or not it is on yet.
    wanted: Arc<AtomicBool>,
    /// Where a file that is missing here may still be.
    second: Option<SecondFiles>,
}

impl fmt::Debug for Sealing {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Sealing")
            .field("keys", &self.keys.is_some())
            .field("enabled", &self.enabled())
            .finish()
    }
}

impl Sealing {
    pub fn with_keys(keys: BlobKeys) -> Self {
        Self {
            keys: Some(Arc::new(keys)),
            enabled: Arc::default(),
            wanted: Arc::default(),
            second: None,
        }
    }

    pub fn with_second_files(mut self, files: Option<SecondFiles>) -> Self {
        self.second = files;
        self
    }

    /// Turns sealing of new writes on or off for every clone of this handle.
    pub fn set_enabled(&self, on: bool) {
        self.enabled.store(on, Ordering::Release);
    }

    pub fn set_wanted(&self, wanted: bool) {
        self.wanted.store(wanted, Ordering::Release);
    }

    pub fn wanted(&self) -> bool {
        self.wanted.load(Ordering::Acquire)
    }

    pub fn enabled(&self) -> bool {
        self.keys.is_some() && self.enabled.load(Ordering::Acquire)
    }

    pub fn has_keys(&self) -> bool {
        self.keys.is_some()
    }

    pub(super) fn keys(&self) -> Option<&BlobKeys> {
        self.keys.as_deref()
    }

    pub(super) fn sealing_keys(&self) -> Option<&BlobKeys> {
        self.enabled().then_some(()).and(self.keys())
    }

    pub(super) fn keys_arc(&self) -> Option<Arc<BlobKeys>> {
        self.keys.clone()
    }

    /// The keys a new upload seals under, when sealing is on.
    pub(super) fn upload_keys(&self) -> Option<Arc<BlobKeys>> {
        self.enabled().then(|| self.keys.clone()).flatten()
    }
}

/// What a blob is called before either on-disk name is chosen.
#[derive(Debug, Clone, Copy)]
pub enum BlobName<'a> {
    /// Content addressed: the sha256 in hex, then a suffix such as `.orig` or a preview size.
    Content {
        sha256_hex: &'a str,
        suffix: &'a str,
    },
    /// A fixed name such as a user's avatar. It names no content, so its sealed copy keeps it
    /// and only gains [`SEALED_SUFFIX`].
    Named(&'a str),
}

impl<'a> BlobName<'a> {
    pub fn content(sha256_hex: &'a str) -> Self {
        Self::Content {
            sha256_hex,
            suffix: "",
        }
    }

    pub fn plain(&self) -> String {
        match self {
            Self::Content { sha256_hex, suffix } => format!("{sha256_hex}{suffix}"),
            Self::Named(name) => (*name).to_owned(),
        }
    }

    /// The keyed name, or `None` for a content name that is not a sha256 (never sealed).
    pub fn keyed(&self, keys: &BlobKeys) -> Option<String> {
        match self {
            Self::Content { sha256_hex, suffix } => {
                let sha: [u8; 32] = from_hex(sha256_hex)?.try_into().ok()?;
                Some(format!("{}{suffix}", keys.stored_name(&sha)))
            }
            Self::Named(name) => Some(format!("{name}{SEALED_SUFFIX}")),
        }
    }
}

/// Where a blob was found, and in which format.
enum Found {
    Plain(File),
    Sealed(File),
}

fn open_existing(path: &Path) -> io::Result<Option<File>> {
    match File::open(path) {
        Ok(file) => Ok(Some(file)),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err),
    }
}

/// Finds the blob, retrying the keyed name once: the sweep writes the sealed copy before it
/// removes the plain one, so a reader that missed both raced it and now finds the sealed copy.
fn locate(dir: &Path, name: BlobName<'_>, sealing: &Sealing) -> io::Result<Found> {
    let keyed = sealing.keys().and_then(|keys| name.keyed(keys));
    let try_keyed = || match &keyed {
        Some(keyed) => open_existing(&dir.join(keyed)),
        None => Ok(None),
    };
    if let Some(file) = try_keyed()? {
        return Ok(Found::Sealed(file));
    }
    if let Some(file) = open_existing(&dir.join(name.plain()))? {
        return Ok(Found::Plain(file));
    }
    if let Some(file) = try_keyed()? {
        return Ok(Found::Sealed(file));
    }
    if let (Some(second), Some(keyed)) = (&sealing.second, &keyed)
        && second.bring(dir, keyed)?
        && let Some(file) = try_keyed()?
    {
        return Ok(Found::Sealed(file));
    }
    Err(io::ErrorKind::NotFound.into())
}

/// Opens the sealed file at `path` under `keys`, whatever its name, for the operator's tools.
pub fn open_sealed_file(path: &Path, keys: &BlobKeys) -> io::Result<BlobFile> {
    BlobFile::sealed(File::open(path)?, keys)
}

/// Opens a blob for blocking reads.
pub fn open_sync(dir: &Path, name: BlobName<'_>, sealing: &Sealing) -> io::Result<BlobFile> {
    match locate(dir, name, sealing)? {
        Found::Plain(file) => BlobFile::plain(file),
        Found::Sealed(file) => BlobFile::sealed(file, keys_for_sealed(sealing)?),
    }
}

fn keys_for_sealed(sealing: &Sealing) -> io::Result<&BlobKeys> {
    sealing
        .keys()
        .ok_or_else(|| io::Error::other("a sealed blob was found without blob keys"))
}

/// Opens a blob for async reads, such as a download served to a client.
pub async fn open(dir: PathBuf, name: OwnedName, sealing: Sealing) -> io::Result<AsyncBlob> {
    blocking(move || match locate(&dir, name.borrow(), &sealing)? {
        Found::Plain(file) => AsyncBlob::plain(file),
        Found::Sealed(file) => AsyncBlob::sealed(file, keys_for_sealed(&sealing)?),
    })
    .await
}

/// Reads a whole blob into memory.
pub async fn read(dir: PathBuf, name: OwnedName, sealing: Sealing) -> io::Result<Vec<u8>> {
    blocking(move || open_sync(&dir, name.borrow(), &sealing)?.read_all()).await
}

/// Writes a whole blob in the format sealing calls for, then removes the other format's copy.
/// For a blob with no ledger entry: a content blob is placed through `content_place`.
pub fn write_sync(
    dir: &Path,
    name: BlobName<'_>,
    bytes: &[u8],
    sealing: &Sealing,
) -> io::Result<()> {
    write_stored_sync(dir, name, bytes, sealing).map(drop)
}

/// [`write_sync`], returning the name the blob is now stored under.
pub(super) fn write_stored_sync(
    dir: &Path,
    name: BlobName<'_>,
    bytes: &[u8],
    sealing: &Sealing,
) -> io::Result<String> {
    Waiting::write(dir, name, bytes, sealing)?.place()
}

/// A whole blob on disk in the format sealing calls for, under a temporary name beside its own.
/// Dropped before it is placed, it leaves nothing.
pub(super) struct Waiting {
    /// Empty once the file is in place.
    temp: PathBuf,
    dir: PathBuf,
    stored: String,
    /// What the copy in the other format is called.
    stale: Option<String>,
}

impl Waiting {
    pub(super) fn write(
        dir: &Path,
        name: BlobName<'_>,
        bytes: &[u8],
        sealing: &Sealing,
    ) -> io::Result<Self> {
        let keyed = sealing.keys().and_then(|keys| name.keyed(keys));
        let (temp, stored, stale) = match (sealing.sealing_keys(), keyed) {
            (Some(keys), Some(keyed)) => {
                let sealed = sealed_blob::seal(keys, bytes);
                let temp = durable::write_temp(dir, &sealed)?;
                (temp, keyed, Some(name.plain()))
            }
            (_, keyed) => (durable::write_temp(dir, bytes)?, name.plain(), keyed),
        };
        Ok(Self {
            temp,
            dir: dir.to_owned(),
            stored,
            stale,
        })
    }

    /// Gives it its name, over what had it, and answers that name.
    pub(super) fn place(mut self) -> io::Result<String> {
        durable::replace(&self.temp, &self.dir.join(&self.stored))?;
        self.temp = PathBuf::new();
        if let Some(stale) = self.stale.take() {
            remove_file(&self.dir.join(stale))?;
        }
        Ok(std::mem::take(&mut self.stored))
    }
}

impl Drop for Waiting {
    fn drop(&mut self) {
        if !self.temp.as_os_str().is_empty() {
            let _ = std::fs::remove_file(&self.temp);
        }
    }
}

/// Where the sealed file `stored_name` in `dir` was placed, read back from the file itself.
pub fn placement_of(dir: &Path, stored_name: String) -> io::Result<Placement> {
    placement_at(&dir.join(&stored_name), stored_name)
}

/// The placement the file at `path` will have once it is moved to `stored_name`.
pub(super) fn placement_at(path: &Path, stored_name: String) -> io::Result<Placement> {
    let mut file = File::open(path)?;
    let mut hasher = Sha256::new();
    let stored_size = io::copy(&mut file, &mut hasher)?;
    Ok(Placement {
        stored_name,
        stored_size,
        stored_sha256: hasher.finalize().into(),
    })
}

/// Whether the file at `path` is the one `placement` recorded; `None` when there is no file.
pub(super) fn holds_placement(path: &Path, placement: &Placement) -> Option<bool> {
    let mut file = match File::open(path) {
        Ok(file) => file,
        Err(err) if err.kind() == io::ErrorKind::NotFound => return None,
        Err(_) => return Some(false),
    };
    if file.metadata().map(|meta| meta.len()).ok() != Some(placement.stored_size) {
        return Some(false);
    }
    let mut hasher = Sha256::new();
    let hashed = io::copy(&mut file, &mut hasher).is_ok();
    Some(hashed && hasher.finalize()[..] == placement.stored_sha256)
}

/// Whether the sealed file at `path` opens whole under `keys`, its plaintext hashing to `sha256`
/// when one is given. Every chunk is opened, so an empty blob has its one chunk checked too.
pub(super) fn opens_whole(path: &Path, keys: &BlobKeys, sha256: Option<[u8; 32]>) -> bool {
    use std::os::unix::fs::FileExt;
    let check = || -> io::Result<bool> {
        let file = File::open(path)?;
        let stored_len = file.metadata()?.len();
        let mut header = [0u8; sealed_blob::HEADER_BYTES];
        file.read_exact_at(&mut header, 0)?;
        let opener = sealed_blob::Opener::new(keys, &header, stored_len)?;
        let mut hasher = Sha256::new();
        let mut chunk = vec![0u8; sealed_blob::SEALED_CHUNK_BYTES];
        for index in 0..opener.chunks() {
            let start = sealed_blob::chunk_offset(index);
            let len = stored_len
                .saturating_sub(start)
                .min(sealed_blob::SEALED_CHUNK_BYTES as u64);
            let sealed = &mut chunk[..len as usize];
            file.read_exact_at(sealed, start)?;
            hasher.update(opener.open_chunk(index, sealed)?);
        }
        Ok(sha256.is_none_or(|sha| hasher.finalize()[..] == sha))
    };
    check().unwrap_or(false)
}

pub async fn write(
    dir: PathBuf,
    name: OwnedName,
    bytes: Vec<u8>,
    sealing: Sealing,
) -> io::Result<()> {
    blocking(move || write_sync(&dir, name.borrow(), &bytes, &sealing)).await
}

/// Removes both formats of a blob; already gone is success.
pub fn remove_sync(dir: &Path, name: BlobName<'_>, sealing: &Sealing) -> io::Result<()> {
    if let Some(keyed) = sealing.keys().and_then(|keys| name.keyed(keys)) {
        remove_file(&dir.join(keyed))?;
    }
    remove_file(&dir.join(name.plain()))
}

pub async fn remove(dir: PathBuf, name: OwnedName, sealing: Sealing) -> io::Result<()> {
    blocking(move || remove_sync(&dir, name.borrow(), &sealing)).await
}

/// Renames a blob in whichever format it is stored, leaving no copy of `to` in the other one. It is
/// on the disk under its new name when this returns.
pub async fn rename(
    dir: PathBuf,
    from: OwnedName,
    to: OwnedName,
    sealing: Sealing,
) -> io::Result<()> {
    blocking(move || {
        let (from, to) = (from.borrow(), to.borrow());
        let keyed = sealing
            .keys()
            .and_then(|keys| Some((from.keyed(keys)?, to.keyed(keys)?)));
        if let Some((keyed_from, keyed_to)) = &keyed
            && dir.join(keyed_from).exists()
        {
            durable::replace(&dir.join(keyed_from), &dir.join(keyed_to))?;
            return remove_file(&dir.join(to.plain()));
        }
        durable::replace(&dir.join(from.plain()), &dir.join(to.plain()))?;
        keyed.map_or(Ok(()), |(_, keyed_to)| remove_file(&dir.join(keyed_to)))
    })
    .await
}

pub(super) fn remove_file(path: &Path) -> io::Result<()> {
    match std::fs::remove_file(path) {
        Err(err) if err.kind() != io::ErrorKind::NotFound => Err(err),
        _ => Ok(()),
    }
}

pub(super) async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> io::Result<T> + Send + 'static,
) -> io::Result<T> {
    crate::blocking::blocking(work)
        .await
        .unwrap_or_else(|e| Err(io::Error::other(e)))
}

/// A [`BlobName`] that can move onto the blocking pool.
#[derive(Debug, Clone)]
pub enum OwnedName {
    Content { sha256_hex: String, suffix: String },
    Named(String),
}

impl OwnedName {
    pub fn content(sha256_hex: &str, suffix: &str) -> Self {
        Self::Content {
            sha256_hex: sha256_hex.to_owned(),
            suffix: suffix.to_owned(),
        }
    }

    pub fn named(name: &str) -> Self {
        Self::Named(name.to_owned())
    }

    pub fn borrow(&self) -> BlobName<'_> {
        match self {
            Self::Content { sha256_hex, suffix } => BlobName::Content { sha256_hex, suffix },
            Self::Named(name) => BlobName::Named(name),
        }
    }
}

/// A stored blob to open later, on any thread.
#[derive(Debug, Clone)]
pub struct BlobRef {
    dir: PathBuf,
    name: OwnedName,
    /// What it is called once a smaller file took its place, which can happen before it is opened.
    or: Option<OwnedName>,
    sealing: Sealing,
}

impl BlobRef {
    pub(super) fn new(dir: PathBuf, name: OwnedName, sealing: Sealing) -> Self {
        Self {
            dir,
            name,
            or: None,
            sealing,
        }
    }

    pub(super) fn or(mut self, name: OwnedName) -> Self {
        self.or = Some(name);
        self
    }

    fn locate(&self) -> io::Result<Found> {
        match (
            locate(&self.dir, self.name.borrow(), &self.sealing),
            &self.or,
        ) {
            (Err(err), Some(or)) if err.kind() == io::ErrorKind::NotFound => {
                locate(&self.dir, or.borrow(), &self.sealing)
            }
            (found, _) => found,
        }
    }

    /// Keeps [`BlobRef::open_sync`] from fetching a missing file from the second place.
    pub(super) fn stay_on_this_disk(&mut self) {
        self.sealing = self.sealing.clone().with_second_files(None);
    }

    /// Opens it for blocking reads; call it on the blocking pool.
    pub fn open_sync(&self) -> io::Result<BlobFile> {
        match self.locate()? {
            Found::Plain(file) => BlobFile::plain(file),
            Found::Sealed(file) => BlobFile::sealed(file, keys_for_sealed(&self.sealing)?),
        }
    }

    pub async fn open(&self) -> io::Result<AsyncBlob> {
        let this = self.clone();
        blocking(move || match this.locate()? {
            Found::Plain(file) => AsyncBlob::plain(file),
            Found::Sealed(file) => AsyncBlob::sealed(file, keys_for_sealed(&this.sealing)?),
        })
        .await
    }

    pub async fn read(&self) -> io::Result<Vec<u8>> {
        let this = self.clone();
        blocking(move || this.open_sync()?.read_all()).await
    }

    pub(super) fn write_sync(&self, bytes: &[u8]) -> io::Result<()> {
        write_sync(&self.dir, self.name.borrow(), bytes, &self.sealing)
    }

    pub(super) fn remove_sync(&self) -> io::Result<()> {
        remove_sync(&self.dir, self.name.borrow(), &self.sealing)
    }
}

/// A received upload waiting in a temp file: plain, or sealed under its own header.
#[derive(Clone)]
pub struct UploadedFile {
    path: PathBuf,
    keys: Option<Arc<BlobKeys>>,
}

impl UploadedFile {
    pub(super) fn new(path: PathBuf, keys: Option<Arc<BlobKeys>>) -> Self {
        Self { path, keys }
    }

    /// Opens it for blocking reads; call it on the blocking pool.
    pub fn open_sync(&self) -> io::Result<BlobFile> {
        let file = File::open(&self.path)?;
        match &self.keys {
            Some(keys) => BlobFile::sealed(file, keys),
            None => BlobFile::plain(file),
        }
    }

    pub async fn read(&self) -> io::Result<Vec<u8>> {
        let file = self.clone();
        blocking(move || file.open_sync()?.read_all()).await
    }

    /// At most the first `limit` bytes.
    pub async fn read_head(&self, limit: u64) -> io::Result<Vec<u8>> {
        let file = self.clone();
        blocking(move || {
            let mut head = Vec::new();
            io::Read::read_to_end(&mut io::Read::take(file.open_sync()?, limit), &mut head)?;
            Ok(head)
        })
        .await
    }
}

#[cfg(test)]
#[path = "blob_store/tests.rs"]
mod tests;
