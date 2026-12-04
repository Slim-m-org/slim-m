// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A resumable session written as `slim-m blob v1` from its first byte.
//!
//! `data.sealed` holds the header and every whole chunk; a whole chunk is written only once a
//! byte past it arrives, so none of them is the last. The unfinished tail lives in `pending`,
//! sealed under a fresh random nonce on every rewrite and tagged with the chunk index it belongs
//! to. Finishing seals the final chunk with the last flag and leaves `final` behind, after which
//! `data.sealed` is an ordinary sealed blob.
//!
//! Every step is ordered so a crash leaves a state that reads back as the bytes acknowledged
//! before it: data is synced before the tail that follows it, a tail whose chunk is already in
//! the data is stale and ignored, and a torn chunk past the last whole one is cut off.

use std::fs::{self, File, OpenOptions};
use std::io::{self, Seek, SeekFrom, Write};
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use futures_util::{Stream, StreamExt};

use super::{AppendError, RunningHash, blocking};
use crate::media::durable;
use crate::media::sealed_blob::{
    BlobError, BlobKeys, CHUNK_BYTES, ChunkCipher, HEADER_BYTES, PENDING_OVERHEAD, SALT_BYTES,
    SEALED_CHUNK_BYTES, new_header, pending_index, plain_len, salt_of,
};

pub(super) const DATA_FILE: &str = "data.sealed";
pub(super) const PENDING_FILE: &str = "pending";
const FINAL_FILE: &str = "final";

pub(super) fn is_sealed(dir: &Path) -> bool {
    dir.join(DATA_FILE).exists()
}

/// Whether the session was finished, after which its data is a complete blob no part may touch.
fn is_final(dir: &Path) -> bool {
    dir.join(FINAL_FILE).exists()
}

pub(super) fn create(dir: &Path) -> io::Result<()> {
    durable::write_atomic(&dir.join(DATA_FILE), &new_header())
}

/// The file whose write time is the session's last activity.
pub(super) fn activity_file(dir: &Path) -> PathBuf {
    let pending = dir.join(PENDING_FILE);
    if pending.exists() {
        pending
    } else {
        dir.join(DATA_FILE)
    }
}

fn whole_chunks(data_len: u64) -> io::Result<u64> {
    data_len
        .checked_sub(HEADER_BYTES as u64)
        .map(|body| body / SEALED_CHUNK_BYTES as u64)
        .ok_or_else(corrupt)
}

fn corrupt() -> io::Error {
    io::Error::from(BlobError::Corrupt)
}

fn read_optional(path: &Path) -> io::Result<Option<Vec<u8>>> {
    match fs::read(path) {
        Ok(bytes) => Ok(Some(bytes)),
        Err(err) if err.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err),
    }
}

/// How many plaintext bytes the session holds, from file lengths alone.
pub(super) fn held(dir: &Path) -> io::Result<u64> {
    let data_len = fs::metadata(dir.join(DATA_FILE))?.len();
    if dir.join(FINAL_FILE).exists() {
        return plain_len(data_len).ok_or_else(corrupt);
    }
    let whole = whole_chunks(data_len)?;
    let tail = read_optional(&dir.join(PENDING_FILE))?
        .filter(|stored| pending_index(stored) == Some(whole))
        .map_or(0, |stored| stored.len() - PENDING_OVERHEAD);
    Ok(whole * CHUNK_BYTES as u64 + tail as u64)
}

/// The header's salt, the whole chunks written and the tail that follows them.
struct Loaded {
    salt: [u8; SALT_BYTES],
    whole: u64,
    tail: Vec<u8>,
}

fn load(dir: &Path, keys: &BlobKeys) -> io::Result<(File, Loaded)> {
    let data = OpenOptions::new()
        .read(true)
        .write(true)
        .open(dir.join(DATA_FILE))?;
    let mut header = [0u8; HEADER_BYTES];
    data.read_exact_at(&mut header, 0)?;
    let salt = salt_of(&header)?;
    let whole = whole_chunks(data.metadata()?.len())?;
    let tail = match read_optional(&dir.join(PENDING_FILE))? {
        Some(stored) => {
            let (index, tail) = keys.open_pending(&salt, &stored)?;
            match index.cmp(&whole) {
                std::cmp::Ordering::Equal => tail,
                std::cmp::Ordering::Less => Vec::new(),
                std::cmp::Ordering::Greater => return Err(corrupt()),
            }
        }
        None => Vec::new(),
    };
    data.set_len(HEADER_BYTES as u64 + whole * SEALED_CHUNK_BYTES as u64)?;
    Ok((data, Loaded { salt, whole, tail }))
}

/// Appends one part's plaintext to a sealed session.
pub(super) struct Appender {
    dir: PathBuf,
    keys: Arc<BlobKeys>,
    data: File,
    cipher: ChunkCipher,
    salt: [u8; SALT_BYTES],
    index: u64,
    tail: Vec<u8>,
    wrote_chunks: bool,
}

impl Appender {
    pub(super) fn open(dir: &Path, keys: Arc<BlobKeys>) -> io::Result<Self> {
        let (mut data, loaded) = load(dir, &keys)?;
        data.seek(SeekFrom::End(0))?;
        Ok(Self {
            dir: dir.to_path_buf(),
            cipher: ChunkCipher::new(&keys, &loaded.salt),
            keys,
            data,
            salt: loaded.salt,
            index: loaded.whole,
            tail: loaded.tail,
            wrote_chunks: false,
        })
    }

    /// Takes more plaintext, writing each chunk once a byte past it has arrived.
    pub(super) fn push(&mut self, mut bytes: &[u8]) -> io::Result<()> {
        while !bytes.is_empty() {
            if self.tail.len() == CHUNK_BYTES {
                let sealed = self.cipher.seal(self.index, false, &self.tail);
                self.data.write_all(&sealed)?;
                self.index += 1;
                self.tail.clear();
                self.wrote_chunks = true;
            }
            let take = (CHUNK_BYTES - self.tail.len()).min(bytes.len());
            self.tail.extend_from_slice(&bytes[..take]);
            bytes = &bytes[take..];
        }
        Ok(())
    }

    /// Persists the tail, after the chunks before it are on disk.
    pub(super) fn save(mut self) -> io::Result<()> {
        if self.wrote_chunks {
            self.data.flush()?;
            self.data.sync_data()?;
        }
        let sealed = self.keys.seal_pending(&self.salt, self.index, &self.tail);
        durable::write_atomic(&self.dir.join(PENDING_FILE), &sealed)
    }
}

/// Seals the final chunk with the last flag, so `data.sealed` becomes a complete blob.
///
/// Safe to repeat after a crash at any point: the final chunk is always rebuilt from the same
/// plaintext at the same index, so it seals to the same bytes.
pub(super) fn finalize(dir: &Path, keys: &BlobKeys) -> io::Result<PathBuf> {
    let data_path = dir.join(DATA_FILE);
    if dir.join(FINAL_FILE).exists() {
        return Ok(data_path);
    }
    let (data, loaded) = load(dir, keys)?;
    let cipher = ChunkCipher::new(keys, &loaded.salt);
    let (index, plain) = if !loaded.tail.is_empty() || loaded.whole == 0 {
        (loaded.whole, loaded.tail)
    } else {
        let index = loaded.whole - 1;
        (index, read_chunk(&data, &cipher, index)?)
    };
    let offset = HEADER_BYTES as u64 + index * SEALED_CHUNK_BYTES as u64;
    let sealed = cipher.seal(index, true, &plain);
    data.write_all_at(&sealed, offset)?;
    data.set_len(offset + sealed.len() as u64)?;
    data.sync_data()?;
    durable::write_atomic(&dir.join(FINAL_FILE), &[])?;
    crate::media::blob_store::remove_file(&dir.join(PENDING_FILE))?;
    Ok(data_path)
}

/// A whole chunk's plaintext: written as a middle chunk, or already sealed as the last one.
fn read_chunk(data: &File, cipher: &ChunkCipher, index: u64) -> io::Result<Vec<u8>> {
    let mut sealed = vec![0u8; SEALED_CHUNK_BYTES];
    data.read_exact_at(
        &mut sealed,
        HEADER_BYTES as u64 + index * SEALED_CHUNK_BYTES as u64,
    )?;
    cipher
        .open(index, false, &sealed)
        .or_else(|_| cipher.open(index, true, &sealed))
        .map_err(io::Error::from)
}

/// Appends `body` to a sealed session, up to `room` bytes. Returns how many arrived and why it
/// stopped; the bytes that did arrive are kept, as on a plain session.
/// A finished session holds every declared byte, so an empty part is a no-op and any byte is
/// one too many, as on a plain session.
async fn refuse_after_final<S, B, E>(body: &mut std::pin::Pin<&mut S>) -> Result<(), AppendError>
where
    S: Stream<Item = Result<B, E>>,
    B: AsRef<[u8]>,
{
    while let Some(chunk) = body.next().await {
        match chunk {
            Ok(chunk) if chunk.as_ref().is_empty() => {}
            Ok(_) => return Err(AppendError::TooLarge),
            Err(_) => return Err(AppendError::Body),
        }
    }
    Ok(())
}

pub(super) async fn append_stream<S, B, E>(
    dir: &Path,
    keys: Arc<BlobKeys>,
    body: S,
    room: u64,
    running: &mut Option<RunningHash>,
) -> Result<(u64, Result<(), AppendError>), AppendError>
where
    S: Stream<Item = Result<B, E>>,
    B: AsRef<[u8]>,
{
    let mut body = std::pin::pin!(body);
    if is_final(dir) {
        return Ok((0, refuse_after_final(&mut body).await));
    }
    let opened = dir.to_path_buf();
    let mut appender = blocking(move || Appender::open(&opened, keys))
        .await
        .map_err(AppendError::Io)?;
    let mut written: u64 = 0;
    let mut outcome = Ok(());
    while let Some(chunk) = body.next().await {
        let Ok(chunk) = chunk else {
            outcome = Err(AppendError::Body);
            break;
        };
        let bytes = chunk.as_ref().to_vec();
        if written + bytes.len() as u64 > room {
            outcome = Err(AppendError::TooLarge);
            break;
        }
        let pushed = blocking(move || {
            appender.push(&bytes)?;
            Ok((appender, bytes))
        })
        .await;
        let bytes = match pushed {
            Ok((back, bytes)) => {
                appender = back;
                bytes
            }
            Err(err) => return Ok((written, Err(AppendError::Io(err)))),
        };
        written += bytes.len() as u64;
        if let Some(running) = running.as_mut() {
            running.update(&bytes);
        }
    }
    blocking(move || appender.save())
        .await
        .map_err(AppendError::Io)?;
    Ok((written, outcome))
}

#[cfg(test)]
#[path = "sealed/tests.rs"]
mod tests;
