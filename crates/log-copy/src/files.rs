// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Uploaded files on their way to the store and back. Each transfer has a connection of its own, so a
//! large one never stands in front of a commit. All of it blocks.

use std::fs::File;
use std::io::{self, BufWriter, Read, Seek, Write};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;

use log_core::{
    DROPS_AT_ONCE, FileAnswer, FileAsk, FileReply, FileSay, PART_LIMIT, Part, SpaceId, Stored,
    Version,
};
use sha2::Digest;

use crate::wire::{Incoming, LOST_AFTER, head, receive_file, send, sum};

/// The copier says every second that it lives, so a longer silence is its end.
const STORE_TAKES: Duration = Duration::from_secs(600);

#[derive(Debug, Clone)]
pub struct Files {
    pub socket: PathBuf,
    pub space: SpaceId,
}

impl Files {
    fn ask(&self, say: FileSay) -> io::Result<Vec<u8>> {
        head(&FileAsk {
            v: Version::default(),
            space: self.space.clone(),
            id: 1,
            ask: say,
        })
    }

    fn answer(from: UnixStream) -> io::Result<FileReply> {
        let mut from = Incoming::new(from);
        let began = std::time::Instant::now();
        loop {
            if let Some(answer) = from.message::<FileAnswer>(LOST_AFTER / 4)? {
                return Ok(answer.answer);
            }
            if from.quiet() > LOST_AFTER * 2 || began.elapsed() > STORE_TAKES {
                return Err(io::ErrorKind::TimedOut.into());
            }
        }
    }

    /// Returns the SHA-256 of what the store has as `file`, which was at `path`.
    pub fn keep(&self, file: Stored, path: &Path) -> io::Result<[u8; 32]> {
        // Read twice through one handle, for somebody may put another file in its place meanwhile.
        let mut from = File::open(path)?;
        let (hash, file_len) = hash_of(&mut from)?;
        from.rewind()?;
        let to = UnixStream::connect(&self.socket)?;
        let bytes = hash.clone().finalize().into();
        let sum = sum(hash)?;
        send(
            &to,
            &self.ask(FileSay::Keep {
                file,
                file_len,
                sum,
            })?,
        )?;
        let mut piece = Vec::with_capacity(PART_LIMIT as usize);
        let mut offset = 0;
        loop {
            piece.clear();
            (&mut from)
                .take(u64::from(PART_LIMIT))
                .read_to_end(&mut piece)?;
            let len = piece.len() as u32;
            let more = offset + u64::from(len) < file_len;
            if more && len == 0 {
                return Err(io::ErrorKind::UnexpectedEof.into());
            }
            let crc = crc32c::crc32c(&piece);
            let part = Part {
                offset,
                more,
                len,
                crc,
            };
            let mut out = self.ask(FileSay::Part(part))?;
            out.extend_from_slice(&piece);
            send(&to, &out)?;
            offset += u64::from(len);
            if !more {
                break;
            }
        }
        match Self::answer(to)? {
            FileReply::Kept => Ok(bytes),
            other => Err(io::Error::other(format!("not kept: {other:?}"))),
        }
    }

    /// Puts it at `path`, whole or not at all. `NotFound` if no store has it.
    pub fn fetch(&self, file: Stored, path: &Path) -> io::Result<()> {
        let folder = path.parent().unwrap_or(Path::new("."));
        let mut name = std::ffi::OsString::from(".tmp-fetch-");
        name.push(path.file_name().unwrap_or_default());
        name.push(format!("-{}", next()));
        let temp = folder.join(name);
        let done = (|| {
            let line = UnixStream::connect(&self.socket)?;
            send(&line, &self.ask(FileSay::Fetch { file })?)?;
            let mut to = BufWriter::new(File::create(&temp)?);
            let mut from = Incoming::new(line);
            receive_file(&mut from, 1, STORE_TAKES, &mut to, |_| Ok(()))?;
            to.flush()?;
            // Somebody may have put a newer one there meanwhile, or fetched the same.
            match std::fs::hard_link(&temp, path) {
                Err(err) if err.kind() == io::ErrorKind::AlreadyExists => Ok(()),
                done => done,
            }
        })();
        let _ = std::fs::remove_file(&temp);
        done
    }

    /// Returns once the store knows that nobody needs these any more.
    pub fn drop(&self, files: &[Stored]) -> io::Result<()> {
        for files in files.chunks(DROPS_AT_ONCE) {
            let line = UnixStream::connect(&self.socket)?;
            let files = files.to_vec();
            send(&line, &self.ask(FileSay::Drop { files })?)?;
            match Self::answer(line)? {
                FileReply::Dropped => {}
                other => return Err(io::Error::other(format!("not dropped: {other:?}"))),
            }
        }
        Ok(())
    }
}

fn hash_of(from: &mut File) -> io::Result<(sha2::Sha256, u64)> {
    let (mut hash, mut len) = (sha2::Sha256::new(), 0);
    let mut piece = vec![0; 1 << 18];
    loop {
        match from.read(&mut piece)? {
            0 => return Ok((hash, len)),
            read => {
                hash.update(&piece[..read]);
                len += read as u64;
            }
        }
    }
}

fn next() -> u64 {
    use std::sync::atomic::{AtomicU64, Ordering};
    static NEXT: AtomicU64 = AtomicU64::new(0);
    NEXT.fetch_add(1, Ordering::Relaxed)
}
