// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Messages of `log-core` on a Unix socket, in the form that `contracts::log` describes.

use std::io::{self, Read, Write};
use std::os::unix::net::UnixStream;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use log_core::{
    CopierToSpace, FileAnswer, FileReply, LogFrame, PART_LIMIT, Part, Position, Record, Sha256,
    SpaceId, Version,
};
use serde::{Serialize, de::DeserializeOwned};
use sha2::Digest;

/// No head is longer, so a reader never makes room for more.
const HEAD_LIMIT: usize = 64 * 1024;

/// The sign of life of a copier: a head of no length. The first one comes at once, the next ones
/// [`ALIVE_EVERY`], from the thread that also decides, so that they stop when it hangs.
pub const ALIVE: [u8; 4] = [0; 4];
pub const ALIVE_EVERY: Duration = Duration::from_secs(1);
/// A copier that says nothing for so long is as good as gone, although its line is still open.
pub const LOST_AFTER: Duration = Duration::from_secs(2);

pub fn head(message: &impl Serialize) -> io::Result<Vec<u8>> {
    let mut out = vec![0; 4];
    serde_json::to_writer(&mut out, message)?;
    let len = out.len() - 4;
    if len > HEAD_LIMIT {
        return Err(io::Error::new(io::ErrorKind::InvalidInput, "head too long"));
    }
    out[..4].copy_from_slice(&(len as u32).to_be_bytes());
    Ok(out)
}

/// The message at the start of `bytes` and its length; `None` while it is not complete.
pub fn read_head<T: DeserializeOwned>(bytes: &[u8]) -> io::Result<Option<(T, usize)>> {
    let Some((len, rest)) = bytes.split_first_chunk::<4>() else {
        return Ok(None);
    };
    let len = u32::from_be_bytes(*len) as usize;
    if len > HEAD_LIMIT {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "head too long"));
    }
    match rest.get(..len) {
        Some(head) => Ok(Some((serde_json::from_slice(head)?, 4 + len))),
        None => Ok(None),
    }
}

/// Unix time in milliseconds.
pub fn now() -> i64 {
    let since = SystemTime::now().duration_since(UNIX_EPOCH);
    since.map_or(0, |since| since.as_millis() as i64)
}

/// Milliseconds since this machine started, also those in which it was suspended. The same for every
/// process on it.
pub fn boot_ms() -> u64 {
    #[repr(C)]
    struct Time {
        seconds: std::ffi::c_long,
        nanos: std::ffi::c_long,
    }
    unsafe extern "C" {
        fn clock_gettime(clock: std::ffi::c_int, time: *mut Time) -> std::ffi::c_int;
    }
    /// From linux/time.h.
    const CLOCK_BOOTTIME: std::ffi::c_int = 7;
    let (seconds, nanos) = (0, 0);
    let mut time = Time { seconds, nanos };
    // SAFETY: `time` has the layout of `struct timespec`.
    let failed = unsafe { clock_gettime(CLOCK_BOOTTIME, &mut time) } != 0;
    assert!(!failed, "Linux has this clock since 2.6.39");
    time.seconds as u64 * 1000 + time.nanos as u64 / 1_000_000
}

/// To a copier, which gets [`LOST_AFTER`] to read more of it, and not that much again for each piece.
pub fn send(mut to: &UnixStream, mut bytes: &[u8]) -> io::Result<()> {
    to.set_write_timeout(Some(LOST_AFTER / 8))?;
    let mut taken = Instant::now();
    while !bytes.is_empty() {
        match to.write(bytes) {
            Ok(0) => return Err(io::ErrorKind::WriteZero.into()),
            Ok(sent) => {
                bytes = &bytes[sent..];
                taken = Instant::now();
            }
            Err(err) if err.kind() == io::ErrorKind::WouldBlock => {
                if taken.elapsed() >= LOST_AFTER {
                    return Err(io::ErrorKind::TimedOut.into());
                }
            }
            Err(err) if err.kind() == io::ErrorKind::Interrupted => {}
            Err(err) => return Err(err),
        }
    }
    Ok(())
}

/// One record with its raw bytes, in as many parts as it takes.
pub fn send_record(
    to: &UnixStream,
    space: &SpaceId,
    (at, record): (Position, &Record),
    settled: Option<Position>,
    bytes: &[u8],
) -> io::Result<()> {
    let mut offset = 0;
    loop {
        let part = &bytes[offset..bytes.len().min(offset + PART_LIMIT as usize)];
        let frame = LogFrame {
            v: Version::default(),
            space: space.clone(),
            since: 0,
            at,
            record: record.clone(),
            settled,
            offset: offset as u64,
            more: offset + part.len() < bytes.len(),
            len: part.len() as u32,
            crc: crc32c::crc32c(part),
            sent: now(),
        };
        let mut out = head(&frame)?;
        out.extend_from_slice(part);
        send(to, &out)?;
        offset += part.len();
        if !frame.more {
            return Ok(());
        }
    }
}

pub fn sum(hash: sha2::Sha256) -> io::Result<Sha256> {
    use std::fmt::Write;
    let mut hex = String::new();
    for byte in hash.finalize() {
        let _ = write!(hex, "{byte:02x}");
    }
    Sha256::new(hex).map_err(io::Error::other)
}

/// The answer to the ask `id`: `here`, then all of `bytes` in parts.
pub fn file(id: u64, bytes: &[u8]) -> io::Result<Vec<u8>> {
    let v = Version::default();
    let answer = |answer| head(&FileAnswer { v, id, answer });
    let mut out = answer(FileReply::Here {
        file_len: bytes.len() as u64,
        sum: sum(sha2::Sha256::new_with_prefix(bytes))?,
    })?;
    let mut offset = 0;
    loop {
        let part = &bytes[offset..bytes.len().min(offset + PART_LIMIT as usize)];
        let more = offset + part.len() < bytes.len();
        out.extend(answer(FileReply::Part(Part {
            offset: offset as u64,
            more,
            len: part.len() as u32,
            crc: crc32c::crc32c(part),
        }))?);
        out.extend_from_slice(part);
        offset += part.len();
        if !more {
            return Ok(out);
        }
    }
}

/// Reads the answer to the ask `id` into `to`, and fails unless all of it came as it was sent.
/// `other` hears what belongs to something else and can end this. No pause may be longer than `pause`.
pub fn receive_file(
    from: &mut Incoming,
    id: u64,
    pause: Duration,
    to: &mut impl Write,
    mut other: impl FnMut(CopierToSpace) -> io::Result<()>,
) -> io::Result<()> {
    let wrong = |what: &str| io::Error::new(io::ErrorKind::InvalidData, what.to_owned());
    let mut said = None;
    let (mut hash, mut len) = (sha2::Sha256::new(), 0);
    loop {
        let message = from.message(pause)?;
        let answer = match message.ok_or(io::ErrorKind::TimedOut)? {
            CopierToSpace::File(answer) if answer.id == id => answer.answer,
            message => {
                other(message)?;
                continue;
            }
        };
        match (answer, &said) {
            (FileReply::Here { file_len, sum }, None) => said = Some((file_len, sum)),
            (FileReply::Part(part), Some(whole)) => {
                let bytes = from.raw(part.part_len()?, pause)?;
                if part.offset != len || crc32c::crc32c(&bytes) != part.crc {
                    return Err(wrong("a part does not fit"));
                }
                to.write_all(&bytes)?;
                hash.update(&bytes);
                len += bytes.len() as u64;
                if part.more {
                    continue;
                }
                return match (len, sum(hash)?) == *whole {
                    true => Ok(()),
                    false => Err(wrong("it is not what was announced")),
                };
            }
            (FileReply::Missing, None) => {
                return Err(io::Error::new(io::ErrorKind::NotFound, "nobody has it now"));
            }
            (answer, _) => return Err(wrong(&format!("an answer out of turn: {answer:?}"))),
        }
    }
}

/// Reads whole messages and keeps what has come of the next one.
pub struct Incoming {
    from: UnixStream,
    bytes: Vec<u8>,
    at: usize,
    heard: Instant,
}

impl Incoming {
    pub fn new(from: UnixStream) -> Self {
        Self {
            from,
            bytes: Vec::new(),
            at: 0,
            heard: Instant::now(),
        }
    }

    /// How long nothing has come, not even a sign of life.
    pub fn quiet(&self) -> Duration {
        self.heard.elapsed()
    }

    /// Whether anything has come at all, now or within `wait`.
    pub fn has_begun(&mut self, wait: Duration) -> io::Result<bool> {
        Ok(!self.bytes.is_empty() || self.fill(wait)?)
    }

    pub fn socket(&self) -> &UnixStream {
        &self.from
    }

    /// `None` if no whole message came in time.
    pub fn message<T: DeserializeOwned>(&mut self, wait: Duration) -> io::Result<Option<T>> {
        let began = Instant::now();
        let mut waited = false;
        loop {
            while self.bytes[self.at..].starts_with(&ALIVE) {
                self.at += ALIVE.len();
            }
            if let Some((message, len)) = read_head(&self.bytes[self.at..])? {
                self.at += len;
                return Ok(Some(message));
            }
            // Signs of life alone must not make this longer.
            let left = wait.saturating_sub(began.elapsed());
            if waited && left.is_zero() {
                return Ok(None);
            }
            self.fill(left)?;
            waited = true;
        }
    }

    /// The raw bytes behind the last message. No pause may be longer than `pause`.
    pub fn raw(&mut self, len: usize, pause: Duration) -> io::Result<Vec<u8>> {
        while self.bytes.len() - self.at < len {
            if !self.fill(pause)? {
                return Err(io::ErrorKind::TimedOut.into());
            }
        }
        let raw = self.bytes[self.at..self.at + len].to_vec();
        self.at += len;
        Ok(raw)
    }

    /// Whether something came in time.
    fn fill(&mut self, wait: Duration) -> io::Result<bool> {
        // The system refuses a wait of nothing.
        let wait = wait.max(Duration::from_millis(1));
        self.from.set_read_timeout(Some(wait))?;
        self.bytes.drain(..std::mem::take(&mut self.at));
        let mut more = [0; 64 * 1024];
        match self.from.read(&mut more) {
            Ok(0) => Err(io::ErrorKind::UnexpectedEof.into()),
            Ok(read) => {
                self.bytes.extend_from_slice(&more[..read]);
                self.heard = Instant::now();
                Ok(true)
            }
            Err(err) if err.kind() == io::ErrorKind::WouldBlock => Ok(false),
            Err(err) => Err(err),
        }
    }
}
