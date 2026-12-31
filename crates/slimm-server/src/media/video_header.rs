// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Reads the size a video is shown at from its container's header, without decoding anything.
//!
//! The files come from strangers, so nothing they say is trusted: every read is a few bytes at a
//! place inside the file, there are at most [`MAX_READS`] of them, no length from the file is ever
//! allocated, and what makes no sense gives no size. Every step of a walk moves forward.

use std::io::{self, Read, Seek, SeekFrom};

use super::Media;

mod mp4;
mod webm;

/// Many times what a real file needs, and still quick on a slow disk.
const MAX_READS: u32 = 512;
/// Wider or taller than any video anybody can play.
const MAX_SIDE: u64 = 16_384;

/// The size of a video in pixels as shown: turned upright and with its pixels made square.
#[derive(Debug, Clone, Copy, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct VideoSize {
    pub width: u32,
    pub height: u32,
}

impl VideoSize {
    /// `width` by `height` pixels of the shape `across` to `down`, on their side when `turned`.
    fn shown(
        (width, height): (u64, u64),
        (across, down): (u64, u64),
        turned: bool,
    ) -> Option<Self> {
        let width = width.checked_mul(across)?.checked_add(down / 2)?;
        let width = width.checked_div(down)?;
        let fits = |side: u64| (1..=MAX_SIDE).contains(&side).then_some(side as u32);
        let (width, height) = (fits(width)?, fits(height)?);
        Some(match turned {
            true => Self {
                width: height,
                height: width,
            },
            false => Self { width, height },
        })
    }
}

/// Why a walk through a header ended early.
enum Stop {
    /// The bytes are not what they should be.
    Nonsense,
    /// The file could not be read.
    Io(io::Error),
}

type Walked<T> = Result<T, Stop>;

/// The file being looked through, and how often it may still be read.
struct Header<'a, F> {
    file: &'a mut F,
    len: u64,
    reads_left: u32,
}

impl<F: Read + Seek> Header<'_, F> {
    fn read<const N: usize>(&mut self, at: u64) -> Walked<[u8; N]> {
        let (bytes, found) = self.peek(at)?;
        match found == N {
            true => Ok(bytes),
            false => Err(Stop::Nonsense),
        }
    }

    /// Up to `N` bytes from `at`, fewer at the end of the file.
    fn peek<const N: usize>(&mut self, at: u64) -> Walked<([u8; N], usize)> {
        let mut bytes = [0; N];
        let there = self.len.saturating_sub(at).min(N as u64) as usize;
        self.reads_left = self.reads_left.checked_sub(1).ok_or(Stop::Nonsense)?;
        self.file.seek(SeekFrom::Start(at)).map_err(Stop::Io)?;
        self.file
            .read_exact(&mut bytes[..there])
            .map_err(Stop::Io)?;
        Ok((bytes, there))
    }
}

/// The shown size of the first video in `file`, which is `len` bytes long. `None` when it names
/// none or is no container known here; an error only when the file could not be read.
fn read_size<F: Read + Seek>(file: &mut F, len: u64) -> io::Result<Option<VideoSize>> {
    let mut header = Header {
        file,
        len,
        reads_left: MAX_READS,
    };
    let found = match header.read::<4>(0) {
        Ok(webm::MAGIC) => webm::size(&mut header),
        Ok(_) => mp4::size(&mut header),
        Err(stop) => Err(stop),
    };
    match found {
        Ok(size) => Ok(size),
        Err(Stop::Nonsense) => Ok(None),
        Err(Stop::Io(err)) => Err(err),
    }
}

impl Media {
    /// The shown size of stored video `sha256_hex`; `None` when its header does not say. Only a
    /// file on this disk is read: none is fetched from the second place for this.
    pub async fn video_size(&self, sha256_hex: &str) -> io::Result<Option<VideoSize>> {
        let mut blob = self.attachment_blob(sha256_hex);
        blob.stay_on_this_disk();
        crate::blocking::blocking(move || {
            let mut file = blob.open_sync()?;
            let len = file.len();
            read_size(&mut file, len)
        })
        .await
        .unwrap_or_else(|panicked| Err(io::Error::other(panicked)))
    }
}

#[cfg(test)]
mod tests;
