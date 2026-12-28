// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The file a Space leaves in: a tar whose every byte follows from a list, so that any part of it
//! can be sent again after a broken connection and nothing has to be written down twice.

use std::fs::File;
use std::io::{self, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};

use axum::body::Bytes;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::sync::mpsc;

use crate::export::tar::{BLOCK, header_block};

const CHUNK: usize = 256 * 1024;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(super) enum Source {
    Text(String),
    /// Below the folder of the pack.
    File(PathBuf),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub(super) struct Entry {
    pub(super) name: String,
    pub(super) size: u64,
    pub(super) source: Source,
}

impl Entry {
    pub(super) fn text(name: String, text: String) -> Self {
        Self {
            name,
            size: text.len() as u64,
            source: Source::Text(text),
        }
    }

    /// What the entry takes in the tar.
    fn room(&self) -> u64 {
        BLOCK as u64 + self.size.next_multiple_of(BLOCK as u64)
    }
}

/// Written down once it is whole.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub(super) struct Pack {
    /// Of the move it belongs to.
    pub(super) id: String,
    pub(super) entries: Vec<Entry>,
    pub(super) mtime: u64,
    pub(super) bytes: u64,
    pub(super) sha256: String,
    /// What could not come along, as its owner knows it.
    pub(super) left_out: Vec<String>,
}

pub(super) fn length(entries: &[Entry]) -> u64 {
    entries.iter().map(Entry::room).sum::<u64>() + 2 * BLOCK as u64
}

/// Sends the bytes from `from` up to `to` of the tar of `entries` to `give`, which says whether it
/// wants more. Blocking.
pub(super) fn write(
    folder: &Path,
    entries: &[Entry],
    mtime: u64,
    (from, to): (u64, u64),
    mut give: impl FnMut(Bytes) -> bool,
) -> io::Result<()> {
    let mut at = 0;
    // The part of a piece beginning at `at` that is asked for.
    let wanted = |at: u64, length: u64| {
        let begin = from.clamp(at, at + length) - at;
        let end = to.clamp(at, at + length) - at;
        (begin, end.max(begin))
    };
    let mut buffer = vec![0u8; CHUNK];
    for entry in entries {
        let next = at + entry.room();
        if next <= from {
            at = next;
            continue;
        }
        if at >= to {
            return Ok(());
        }
        let header = header_block(&entry.name, entry.size, mtime)?;
        let (begin, end) = wanted(at, BLOCK as u64);
        if begin < end
            && !give(Bytes::copy_from_slice(
                &header[begin as usize..end as usize],
            ))
        {
            return Ok(());
        }
        at += BLOCK as u64;
        let (begin, end) = wanted(at, entry.size);
        match &entry.source {
            Source::Text(text) if begin < end => {
                let part = &text.as_bytes()[begin as usize..end as usize];
                if !give(Bytes::copy_from_slice(part)) {
                    return Ok(());
                }
            }
            Source::File(path) if begin < end => {
                let mut file = File::open(folder.join(path))?;
                file.seek(SeekFrom::Start(begin))?;
                let mut left = end - begin;
                while left > 0 {
                    let most = usize::try_from(left).map_or(CHUNK, |left| left.min(CHUNK));
                    file.read_exact(&mut buffer[..most])?;
                    if !give(Bytes::copy_from_slice(&buffer[..most])) {
                        return Ok(());
                    }
                    left -= most as u64;
                }
            }
            _ => {}
        }
        at += entry.size;
        let (begin, end) = wanted(at, next - at);
        if begin < end && !give(Bytes::from(vec![0; (end - begin) as usize])) {
            return Ok(());
        }
        at = next;
    }
    let (begin, end) = wanted(at, 2 * BLOCK as u64);
    if begin < end {
        give(Bytes::from(vec![0; (end - begin) as usize]));
    }
    Ok(())
}

pub(super) fn sha256_of(path: &Path) -> io::Result<String> {
    let mut file = File::open(path)?;
    let mut sum = Sha256::new();
    let mut buffer = vec![0u8; CHUNK];
    loop {
        match file.read(&mut buffer)? {
            0 => return Ok(crate::media::to_hex(&sum.finalize())),
            read => sum.update(&buffer[..read]),
        }
    }
}

impl Pack {
    /// Its bytes from `from` up to `to`, as they are read.
    pub(super) fn stream(
        self: std::sync::Arc<Self>,
        folder: PathBuf,
        part: (u64, u64),
    ) -> mpsc::Receiver<io::Result<Bytes>> {
        let (send, receive) = mpsc::channel(4);
        tokio::task::spawn_blocking(move || {
            let give = |bytes| send.blocking_send(Ok(bytes)).is_ok();
            if let Err(error) = write(&folder, &self.entries, self.mtime, part, give) {
                tracing::error!(%error, "the pack could not be read to its end");
                let _ = send.blocking_send(Err(error));
            }
        });
        receive
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn all(folder: &Path, entries: &[Entry], part: (u64, u64)) -> Vec<u8> {
        let mut out = Vec::new();
        let give = |bytes: Bytes| {
            out.extend_from_slice(&bytes);
            true
        };
        write(folder, entries, 7, part, give).unwrap();
        out
    }

    #[test]
    fn any_part_is_the_same_bytes_again() {
        let folder = std::env::temp_dir().join(format!("slimm-pack-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        std::fs::write(folder.join("one"), vec![3u8; 1300]).unwrap();
        let long = format!("{}/{}", "folder".repeat(10), "n".repeat(80));
        let entries = [
            Entry::text("README".into(), "read me".into()),
            Entry {
                name: long,
                size: 1300,
                source: Source::File("one".into()),
            },
            Entry::text("empty".into(), String::new()),
        ];
        let whole = all(&folder, &entries, (0, u64::MAX));
        assert_eq!(whole.len() as u64, length(&entries));
        for from in (0..whole.len()).step_by(97) {
            for to in (from..=whole.len()).step_by(211) {
                let part = all(&folder, &entries, (from as u64, to as u64));
                assert!(part == whole[from..to], "{from}..{to}");
            }
        }
        std::fs::remove_dir_all(folder).unwrap();
    }
}
