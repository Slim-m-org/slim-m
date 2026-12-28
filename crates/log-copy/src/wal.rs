// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! SQLite's write-ahead log as bytes (sqlite.org/fileformat2.html, section 4).

use std::io;

use log_core::{Hex16, Mark, Record};

pub const HEADER: u64 = 32;
pub const FRAME_HEAD: u64 = 24;

/// A point in the log: behind one commit. The running checksum names everything before it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Place {
    pub salt: [u32; 2],
    pub end: u64,
    pub sum: [u32; 2],
}

impl Place {
    /// No log at all: the database file alone is the state.
    pub const EMPTY: Self = Self {
        salt: [0; 2],
        end: 0,
        sum: [0; 2],
    };

    pub fn mark(&self) -> Mark {
        Mark {
            log: hex(self.salt),
            end: self.end,
            sum: hex(self.sum),
        }
    }

    pub fn read(mark: &Mark) -> io::Result<Self> {
        let word = |hex: &Hex16, at: usize| {
            u32::from_str_radix(&hex.as_str()[at..at + 8], 16).map_err(io::Error::other)
        };
        let words = |hex: &Hex16| Ok::<_, io::Error>([word(hex, 0)?, word(hex, 8)?]);
        Ok(Self {
            salt: words(&mark.log)?,
            end: mark.end,
            sum: words(&mark.sum)?,
        })
    }
}

/// Eight bytes as they stand in the log.
pub fn hex([a, b]: [u32; 2]) -> Hex16 {
    Hex16::new(format!("{a:08x}{b:08x}")).expect("16 hex digits")
}

#[derive(Debug, Clone, Copy)]
pub struct Header {
    big_endian: bool,
    pub page: u64,
    pub salt: [u32; 2],
    sum: [u32; 2],
}

fn be(bytes: &[u8], at: usize) -> u32 {
    u32::from_be_bytes([bytes[at], bytes[at + 1], bytes[at + 2], bytes[at + 3]])
}

fn checksum(big_endian: bool, bytes: &[u8], mut sum: [u32; 2]) -> [u32; 2] {
    for pair in bytes.chunks_exact(8) {
        let word = |at: usize| {
            let raw = [pair[at], pair[at + 1], pair[at + 2], pair[at + 3]];
            if big_endian {
                u32::from_be_bytes(raw)
            } else {
                u32::from_le_bytes(raw)
            }
        };
        sum[0] = sum[0].wrapping_add(word(0)).wrapping_add(sum[1]);
        sum[1] = sum[1].wrapping_add(word(4)).wrapping_add(sum[0]);
    }
    sum
}

impl Header {
    pub fn read(bytes: &[u8]) -> Option<Self> {
        if bytes.len() < HEADER as usize {
            return None;
        }
        let big_endian = match be(bytes, 0) {
            0x377f_0682 => false,
            0x377f_0683 => true,
            _ => return None,
        };
        let sum = [be(bytes, 24), be(bytes, 28)];
        let page = u64::from(be(bytes, 8));
        let sane = page.is_power_of_two() && (512..=65536).contains(&page);
        (sane && checksum(big_endian, &bytes[..24], [0; 2]) == sum).then_some(Self {
            big_endian,
            page,
            salt: [be(bytes, 16), be(bytes, 20)],
            sum,
        })
    }

    /// For frames without the header in front of them.
    pub fn inside(big_endian: bool, page: u64, salt: [u32; 2]) -> Option<Self> {
        let sane = page.is_power_of_two() && (512..=65536).contains(&page);
        sane.then_some(Self {
            big_endian,
            page,
            salt,
            sum: [0; 2],
        })
    }

    /// The number and the content of each page in `frames`.
    pub fn pages<'a>(&self, frames: &'a [u8]) -> impl Iterator<Item = (u32, &'a [u8])> {
        let frames = frames.chunks_exact(self.frame() as usize);
        frames.map(|frame| (be(frame, 0), &frame[FRAME_HEAD as usize..]))
    }

    /// The place directly behind the header, before any frame.
    pub fn start(&self) -> Place {
        Place {
            salt: self.salt,
            end: HEADER,
            sum: self.sum,
        }
    }

    pub fn frame(&self) -> u64 {
        self.page + FRAME_HEAD
    }

    /// Every valid commit in `bytes`, which begin at `from`; stops at the first frame that does not fit, as SQLite does.
    pub fn commits(&self, from: Place, bytes: &[u8]) -> Vec<Commit> {
        let (mut found, mut sum, mut end) = (Vec::new(), from.sum, from.end);
        for frame in bytes.chunks_exact(self.frame() as usize) {
            let (head, page) = frame.split_at(FRAME_HEAD as usize);
            if [be(head, 8), be(head, 12)] != self.salt {
                break;
            }
            sum = checksum(self.big_endian, &head[..8], sum);
            sum = checksum(self.big_endian, page, sum);
            if [be(head, 16), be(head, 20)] != sum {
                break;
            }
            end += self.frame();
            let pages = be(head, 4);
            if pages != 0 {
                let salt = self.salt;
                found.push(Commit {
                    place: Place { salt, end, sum },
                    pages,
                });
            }
        }
        found
    }
}

#[derive(Debug, Clone, Copy)]
pub struct Commit {
    pub place: Place,
    /// The size of the database in pages after this commit.
    pub pages: u32,
}

/// The header and every valid commit of a whole log file.
pub fn scan(log: &[u8]) -> Option<(Header, Vec<Commit>)> {
    let header = Header::read(log)?;
    let commits = header.commits(header.start(), &log[HEADER as usize..]);
    Some((header, commits))
}

/// Whether the last commit in `bytes` is `after`. They follow `before`, or are a log from its beginning.
fn leads(before: Option<Place>, after: &Mark, bytes: &[u8]) -> bool {
    let last = |commits: Vec<Commit>| commits.last().map(|commit| commit.place.mark());
    let Some(before) = before else {
        return scan(bytes).and_then(|(_, commits)| last(commits)).as_ref() == Some(after);
    };
    // The page size stands in the database, which may still be on its way here.
    (9..=16).any(|bits| {
        let headers = [false, true].map(|big| Header::inside(big, 1 << bits, before.salt));
        let fits = |header: Header| last(header.commits(before, bytes)).as_ref() == Some(after);
        (bytes.len() as u64).is_multiple_of((1 << bits) + FRAME_HEAD)
            && headers.into_iter().flatten().any(fits)
    })
}

/// Whether what came with a record is what it says. Nothing else may be confirmed: nobody could use it.
pub fn belongs(record: &Record, bytes: &[u8]) -> io::Result<bool> {
    Ok(match record {
        Record::Commit { before, after, .. } => {
            let before = (before.log == after.log).then(|| Place::read(before));
            leads(before.transpose()?, after, bytes)
        }
        Record::Base {
            file_len, after, ..
        } => match bytes.split_at_checked(*file_len as usize) {
            Some((_, log)) => log.is_empty() || leads(None, after, log),
            None => false,
        },
        // Only the server that wrote it can judge it.
        Record::Note { .. } => true,
        _ => bytes.is_empty(),
    })
}
