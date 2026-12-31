// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One picture made smaller: read, encoded, written, and read back from the disk before anybody
//! relies on it.

use std::io::{self, Read};
use std::time::Duration;

use tokio::sync::OwnedSemaphorePermit;

use crate::http::panic_guard::spawn_blocking_contained;
use crate::media::compress::{self, Candidate, Compressed, Metadata};
use crate::media::{BlobFile, BlobRef, Media, PendingAttachment, UploadedFile, from_hex};
use crate::store::smaller::SmallerFile;

/// As much of a file as tells its format and size, before any memory is asked for the rest.
const HEAD_BYTES: u64 = 1024 * 1024;
/// How long a stored file waits for memory that nothing else wants before the caller looks around.
const SPARE_WAIT: Duration = Duration::from_secs(10);
const SPARE_AGAIN: Duration = Duration::from_millis(250);

/// A file that can be opened again and again.
#[derive(Clone)]
pub(crate) enum Source {
    Stored(BlobRef),
    Sent(UploadedFile),
}

impl Source {
    fn open(&self) -> io::Result<BlobFile> {
        match self {
            Self::Stored(file) => file.open_sync(),
            Self::Sent(file) => file.open_sync(),
        }
    }
}

/// How memory is asked for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Room {
    /// In line with uploads.
    InLine,
    /// Only what nobody else wants.
    Spare,
}

/// A smaller file, on disk under a temporary name, and how its row will describe it.
pub(crate) struct Smaller {
    pub(crate) file: PendingAttachment,
    pub(crate) row: SmallerFile,
}

pub(crate) enum Looked<T> {
    Smaller(T),
    /// Nothing to gain, or no kind that is made smaller.
    Stays,
    /// This server never has the memory for it.
    TooLarge,
    /// There is no memory for it right now.
    Busy,
}

/// The encoded picture, with the memory it was made in still held.
pub(crate) struct Made {
    pub(crate) compressed: Compressed,
    from: Candidate,
    _room: OwnedSemaphorePermit,
}

/// Makes a smaller file of `source`, which is `size` bytes long, and has it on disk.
pub(crate) async fn look_at(
    media: &Media,
    source: Source,
    size: u64,
    metadata: Metadata,
    room: Room,
) -> io::Result<Looked<Smaller>> {
    let _turn = media.shrinking_turn().await;
    let made = match encode(media, source, size, metadata, room).await? {
        Looked::Smaller(made) => made,
        Looked::Stays => return Ok(Looked::Stays),
        Looked::TooLarge => return Ok(Looked::TooLarge),
        Looked::Busy => return Ok(Looked::Busy),
    };
    let size = i64::try_from(made.compressed.bytes.len()).unwrap_or(i64::MAX);
    let content_type = made.compressed.content_type;
    let file = media.hold_small(made.compressed.bytes).await?;
    let row = SmallerFile {
        size,
        content_type,
        sha256: from_hex(file.hex_id()).unwrap_or_default(),
    };
    let (written, from) = (file.received(), made.from);
    let is_whole = spawn_blocking_contained(move || {
        let bytes = written.open_sync()?.read_all()?;
        Ok::<_, io::Error>(compress::is_whole(from, &bytes))
    })
    .await;
    match is_whole {
        Ok(Ok(true)) => Ok(Looked::Smaller(Smaller { file, row })),
        Ok(Ok(false)) | Err(_) => {
            tracing::warn!("a smaller picture did not come out whole and is not used");
            file.abandon().await?;
            Ok(Looked::Stays)
        }
        Ok(Err(err)) => Err(err),
    }
}

/// The same in memory only, for an estimate that changes nothing: what this counts, a pass keeps.
pub(crate) async fn try_out(
    media: &Media,
    source: Source,
    size: u64,
    metadata: Metadata,
) -> io::Result<Looked<usize>> {
    let _turn = media.shrinking_turn().await;
    let made = match encode(media, source, size, metadata, Room::Spare).await? {
        Looked::Smaller(made) => made,
        Looked::Stays => return Ok(Looked::Stays),
        Looked::TooLarge => return Ok(Looked::TooLarge),
        Looked::Busy => return Ok(Looked::Busy),
    };
    let looked = spawn_blocking_contained(move || {
        let bytes = &made.compressed.bytes;
        match compress::is_whole(made.from, bytes) {
            true => Looked::Smaller(bytes.len()),
            false => Looked::Stays,
        }
    });
    Ok(looked.await.unwrap_or(Looked::Stays))
}

async fn encode(
    media: &Media,
    source: Source,
    size: u64,
    metadata: Metadata,
    room: Room,
) -> io::Result<Looked<Made>> {
    let head = read(&source, HEAD_BYTES).await?;
    let Some(kind) = compress::shrinkable_kind(&head) else {
        return Ok(Looked::Stays);
    };
    if size > compress::MAX_SOURCE_BYTES {
        return Ok(Looked::Stays);
    }
    let candidate = match compress::inspect(kind, &head) {
        Some(candidate) => candidate,
        // The size can stand behind a long profile or preview, so the whole file is asked.
        None if size > HEAD_BYTES => {
            let _room = match admit(media, size, room).await {
                Ok(held) => held,
                Err(why) => return Ok(why.into()),
            };
            match compress::inspect(kind, &read(&source, u64::MAX).await?) {
                Some(candidate) => candidate,
                None => return Ok(Looked::Stays),
            }
        }
        None => return Ok(Looked::Stays),
    };
    drop(head);
    let estimate = compress::peak_bytes(candidate, size, &compress::DEFAULT_SETTINGS);
    let held = match admit(media, estimate, room).await {
        Ok(held) => held,
        Err(why) => return Ok(why.into()),
    };
    let made = spawn_blocking_contained(move || {
        let bytes = source.open()?.read_all()?;
        // An animation tells itself only by the whole file.
        let Some(candidate) = compress::inspect(kind, &bytes) else {
            return Ok(None);
        };
        Ok::<_, io::Error>(compress::shrink(candidate, &bytes, metadata))
    })
    .await;
    match made {
        Ok(Ok(Some(compressed))) => Ok(Looked::Smaller(Made {
            compressed,
            from: candidate,
            _room: held,
        })),
        Ok(Ok(None)) => Ok(Looked::Stays),
        Ok(Err(err)) => Err(err),
        Err(err) => {
            tracing::error!(error = ?err, "making a picture smaller panicked; it stays as it is");
            Ok(Looked::Stays)
        }
    }
}

enum NoRoom {
    Ever,
    Now,
}

impl<T> From<NoRoom> for Looked<T> {
    fn from(why: NoRoom) -> Self {
        match why {
            NoRoom::Ever => Self::TooLarge,
            NoRoom::Now => Self::Busy,
        }
    }
}

async fn admit(media: &Media, bytes: u64, room: Room) -> Result<OwnedSemaphorePermit, NoRoom> {
    if !media.memory_fits(bytes) {
        return Err(NoRoom::Ever);
    }
    if room == Room::InLine {
        return media.admit_memory(bytes).await.ok_or(NoRoom::Now);
    }
    let spare = async {
        loop {
            if let Some(held) = media.admit_spare_memory(bytes) {
                return held;
            }
            tokio::time::sleep(SPARE_AGAIN).await;
        }
    };
    let held = tokio::time::timeout(SPARE_WAIT, spare).await;
    held.map_err(|_| NoRoom::Now)
}

async fn read(source: &Source, limit: u64) -> io::Result<Vec<u8>> {
    let source = source.clone();
    let read = crate::blocking::blocking(move || {
        let mut bytes = Vec::new();
        source.open()?.take(limit).read_to_end(&mut bytes)?;
        Ok(bytes)
    });
    read.await.map_err(io::Error::other)?
}

#[cfg(test)]
mod tests;
