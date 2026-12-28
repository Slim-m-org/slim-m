// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Readers over a stored blob that is either plain or `slim-m blob v1`, with plaintext offsets.
//!
//! A sealed blob is read one chunk at a time with a positional read, so a seek costs nothing and a
//! range read opens only the chunks it touches. The async reader does each chunk read on the
//! blocking pool and returns, so a slow client never holds a blocking thread between reads.

use std::fs::File;
use std::future::Future;
use std::io::{self, Read, Seek, SeekFrom};
use std::os::unix::fs::FileExt;
use std::pin::Pin;
use std::sync::Arc;
use std::task::{Context, Poll, ready};

use tokio::io::{AsyncRead, AsyncSeek, ReadBuf};
use tokio::task::JoinHandle;

use super::sealed_blob::{
    BlobError, BlobKeys, CHUNK_BYTES, HEADER_BYTES, Opener, SEALED_CHUNK_BYTES, chunk_of,
    chunk_offset, plain_len,
};

impl From<BlobError> for io::Error {
    fn from(err: BlobError) -> Self {
        io::Error::new(io::ErrorKind::InvalidData, err)
    }
}

/// One open sealed blob: the file, its opener and both of its lengths.
struct Sealed {
    file: Arc<File>,
    opener: Arc<Opener>,
    stored_len: u64,
}

impl Sealed {
    fn open(file: File, keys: &BlobKeys) -> io::Result<(Self, u64)> {
        let stored_len = file.metadata()?.len();
        let mut header = [0u8; HEADER_BYTES];
        file.read_exact_at(&mut header, 0)
            .map_err(|_| io::Error::from(BlobError::NotABlob))?;
        let opener = Opener::new(keys, &header, stored_len)?;
        let len = plain_len(stored_len).ok_or(BlobError::Corrupt)?;
        let sealed = Self {
            file: Arc::new(file),
            opener: Arc::new(opener),
            stored_len,
        };
        Ok((sealed, len))
    }

    fn chunk(&self, index: u64) -> io::Result<Vec<u8>> {
        read_chunk(&self.file, &self.opener, self.stored_len, index)
    }

    fn verify(&self) -> io::Result<()> {
        let chunks = self
            .stored_len
            .saturating_sub(HEADER_BYTES as u64)
            .div_ceil(SEALED_CHUNK_BYTES as u64);
        (0..chunks.max(1)).try_for_each(|index| self.chunk(index).map(drop))
    }
}

fn read_chunk(file: &File, opener: &Opener, stored_len: u64, index: u64) -> io::Result<Vec<u8>> {
    let start = chunk_offset(index);
    let end = (start + SEALED_CHUNK_BYTES as u64).min(stored_len);
    let mut sealed = vec![0u8; end.saturating_sub(start) as usize];
    file.read_exact_at(&mut sealed, start)?;
    Ok(opener.open_chunk(index, &sealed)?)
}

/// The plaintext chunk last opened, kept so sequential reads open each chunk once.
struct Cached {
    index: u64,
    bytes: Arc<Vec<u8>>,
}

impl Cached {
    /// The cached plaintext from `pos` to the chunk's end, when `pos` falls in this chunk.
    fn from(&self, pos: u64) -> Option<&[u8]> {
        let start = self.index * CHUNK_BYTES as u64;
        let at = pos.checked_sub(start)? as usize;
        (at < self.bytes.len()).then(|| &self.bytes[at..])
    }
}

fn seek_target(pos: u64, len: u64, to: SeekFrom) -> io::Result<u64> {
    let target = match to {
        SeekFrom::Start(at) => Some(at),
        SeekFrom::End(delta) => len.checked_add_signed(delta),
        SeekFrom::Current(delta) => pos.checked_add_signed(delta),
    };
    target.ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "seek before the start"))
}

/// A blocking reader over a stored blob, for decoders that need `Read + Seek`.
pub struct BlobFile {
    inner: SyncInner,
    len: u64,
}

enum SyncInner {
    Plain(File),
    Sealed {
        sealed: Sealed,
        pos: u64,
        cached: Option<Cached>,
    },
}

impl BlobFile {
    pub(super) fn plain(file: File) -> io::Result<Self> {
        let len = file.metadata()?.len();
        Ok(Self {
            inner: SyncInner::Plain(file),
            len,
        })
    }

    pub(super) fn sealed(file: File, keys: &BlobKeys) -> io::Result<Self> {
        let (sealed, len) = Sealed::open(file, keys)?;
        Ok(Self {
            inner: SyncInner::Sealed {
                sealed,
                pos: 0,
                cached: None,
            },
            len,
        })
    }

    /// The plaintext length.
    pub fn len(&self) -> u64 {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// Authenticates every chunk of a sealed blob; a plain one has nothing to check.
    pub fn verify(&self) -> io::Result<()> {
        match &self.inner {
            SyncInner::Plain(_) => Ok(()),
            SyncInner::Sealed { sealed, .. } => sealed.verify(),
        }
    }

    /// Authenticates only the first chunk of a sealed blob, which tells whether the key fits.
    pub(super) fn verify_start(&self) -> io::Result<()> {
        match &self.inner {
            SyncInner::Plain(_) => Ok(()),
            SyncInner::Sealed { sealed, .. } => sealed.chunk(0).map(drop),
        }
    }

    pub fn read_all(mut self) -> io::Result<Vec<u8>> {
        let mut out = Vec::with_capacity(self.len as usize);
        self.read_to_end(&mut out)?;
        Ok(out)
    }
}

impl Read for BlobFile {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let len = self.len;
        match &mut self.inner {
            SyncInner::Plain(file) => file.read(buf),
            SyncInner::Sealed {
                sealed,
                pos,
                cached,
            } => {
                if *pos >= len || buf.is_empty() {
                    return Ok(0);
                }
                if cached.as_ref().and_then(|c| c.from(*pos)).is_none() {
                    let index = chunk_of(*pos);
                    let bytes = Arc::new(sealed.chunk(index)?);
                    *cached = Some(Cached { index, bytes });
                }
                let available = cached.as_ref().and_then(|c| c.from(*pos)).unwrap_or(&[]);
                let n = available.len().min(buf.len());
                buf[..n].copy_from_slice(&available[..n]);
                *pos += n as u64;
                Ok(n)
            }
        }
    }
}

impl Seek for BlobFile {
    fn seek(&mut self, to: SeekFrom) -> io::Result<u64> {
        let len = self.len;
        match &mut self.inner {
            SyncInner::Plain(file) => file.seek(to),
            SyncInner::Sealed { pos, .. } => {
                *pos = seek_target(*pos, len, to)?;
                Ok(*pos)
            }
        }
    }
}

/// An async reader over a stored blob, served straight to a client.
pub struct AsyncBlob {
    inner: AsyncInner,
    len: u64,
}

enum AsyncInner {
    Plain(tokio::fs::File),
    Sealed(SealedReader),
}

struct SealedReader {
    sealed: Arc<Sealed>,
    pos: u64,
    cached: Option<Cached>,
    pending: Option<(u64, JoinHandle<io::Result<Vec<u8>>>)>,
}

impl AsyncBlob {
    pub(super) fn plain(file: File) -> io::Result<Self> {
        let len = file.metadata()?.len();
        Ok(Self {
            inner: AsyncInner::Plain(tokio::fs::File::from_std(file)),
            len,
        })
    }

    pub(super) fn sealed(file: File, keys: &BlobKeys) -> io::Result<Self> {
        let (sealed, len) = Sealed::open(file, keys)?;
        Ok(Self {
            inner: AsyncInner::Sealed(SealedReader {
                sealed: Arc::new(sealed),
                pos: 0,
                cached: None,
                pending: None,
            }),
            len,
        })
    }

    /// The plaintext length.
    pub fn len(&self) -> u64 {
        self.len
    }

    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// Authenticates every chunk of a sealed blob without moving the read position.
    pub async fn verify(&self) -> io::Result<()> {
        let AsyncInner::Sealed(reader) = &self.inner else {
            return Ok(());
        };
        let sealed = Arc::clone(&reader.sealed);
        tokio::task::spawn_blocking(move || sealed.verify())
            .await
            .map_err(io::Error::other)?
    }
}

impl SealedReader {
    fn poll_chunk(&mut self, cx: &mut Context<'_>, index: u64) -> Poll<io::Result<()>> {
        if self.pending.as_ref().is_none_or(|(at, _)| *at != index) {
            let sealed = Arc::clone(&self.sealed);
            let read = tokio::task::spawn_blocking(move || sealed.chunk(index));
            self.pending = Some((index, read));
        }
        let (_, read) = self.pending.as_mut().expect("set just above");
        let bytes = ready!(Pin::new(read).poll(cx)).map_err(io::Error::other)??;
        self.pending = None;
        self.cached = Some(Cached {
            index,
            bytes: Arc::new(bytes),
        });
        Poll::Ready(Ok(()))
    }
}

impl AsyncRead for AsyncBlob {
    fn poll_read(
        self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<io::Result<()>> {
        let this = self.get_mut();
        let len = this.len;
        let reader = match &mut this.inner {
            AsyncInner::Plain(file) => return Pin::new(file).poll_read(cx, buf),
            AsyncInner::Sealed(reader) => reader,
        };
        if reader.pos >= len || buf.remaining() == 0 {
            return Poll::Ready(Ok(()));
        }
        if reader
            .cached
            .as_ref()
            .and_then(|c| c.from(reader.pos))
            .is_none()
        {
            ready!(reader.poll_chunk(cx, chunk_of(reader.pos)))?;
        }
        let available = reader
            .cached
            .as_ref()
            .and_then(|c| c.from(reader.pos))
            .unwrap_or(&[]);
        let n = available.len().min(buf.remaining());
        buf.put_slice(&available[..n]);
        reader.pos += n as u64;
        Poll::Ready(Ok(()))
    }
}

impl AsyncSeek for AsyncBlob {
    fn start_seek(self: Pin<&mut Self>, to: SeekFrom) -> io::Result<()> {
        let this = self.get_mut();
        let len = this.len;
        match &mut this.inner {
            AsyncInner::Plain(file) => Pin::new(file).start_seek(to),
            AsyncInner::Sealed(reader) => {
                reader.pos = seek_target(reader.pos, len, to)?;
                Ok(())
            }
        }
    }

    fn poll_complete(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<io::Result<u64>> {
        match &mut self.get_mut().inner {
            AsyncInner::Plain(file) => Pin::new(file).poll_complete(cx),
            AsyncInner::Sealed(reader) => Poll::Ready(Ok(reader.pos)),
        }
    }
}

#[cfg(test)]
#[path = "blob_io/tests.rs"]
mod tests;
