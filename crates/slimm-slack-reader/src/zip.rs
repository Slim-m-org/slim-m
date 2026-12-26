// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The little of the zip format an export uses, read without trusting any of it: names are only
//! compared, never opened, and every size is checked against the file and against a limit.

use std::fs::File;
use std::io::{self, BufReader, Read, Seek, SeekFrom};

use flate2::Crc;
use flate2::read::DeflateDecoder;

use crate::Broken;

const END: u32 = 0x0605_4b50;
const END_64: u32 = 0x0606_4b50;
const PLACE_OF_END_64: u32 = 0x0706_4b50;
const LISTED: u32 = 0x0201_4b50;
const LOCAL: u32 = 0x0403_4b50;
const END_SIZE: u64 = 22;
/// The longest comment that may stand after the end record.
const LONGEST_COMMENT: u64 = 0xffff;
/// Far more days than ten years of ten thousand channels that were each used on a few of them.
const MOST_ENTRIES: u64 = 5_000_000;
/// Text of messages shrinks to a tenth, and hardly ever to less than a fiftieth.
const MOST_SHRUNK: u64 = 300;
/// Below this a high ratio is harmless, and small files of blanks have one.
const SMALL: u64 = 16 << 20;
/// One day of one channel; the largest real ones have a few dozen megabytes.
const LARGEST: u64 = 4 << 30;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub name: String,
    pub offset: u64,
    pub packed: u64,
    pub size: u64,
    pub is_deflated: bool,
    pub crc: u32,
}

fn u16_at(bytes: &[u8], at: usize) -> u64 {
    u64::from(u16::from_le_bytes([bytes[at], bytes[at + 1]]))
}

fn u32_at(bytes: &[u8], at: usize) -> u32 {
    u32::from_le_bytes(bytes[at..at + 4].try_into().expect("four bytes"))
}

fn u64_at(bytes: &[u8], at: usize) -> u64 {
    u64::from_le_bytes(bytes[at..at + 8].try_into().expect("eight bytes"))
}

/// Where the list of files stands and how many it names.
struct Directory {
    offset: u64,
    entries: u64,
}

fn read_at<const N: usize>(file: &mut File, at: u64) -> io::Result<[u8; N]> {
    let mut bytes = [0; N];
    file.seek(SeekFrom::Start(at))?;
    file.read_exact(&mut bytes)?;
    Ok(bytes)
}

fn directory(file: &mut File, length: u64) -> Result<Directory, Broken> {
    if length < END_SIZE {
        return Err(Broken::NoZip);
    }
    let tail = length.min(END_SIZE + LONGEST_COMMENT);
    let mut bytes = vec![0; tail as usize];
    file.seek(SeekFrom::Start(length - tail))?;
    file.read_exact(&mut bytes)?;
    let last = bytes.len() - END_SIZE as usize;
    let at = (0..=last).rev().find(|&at| u32_at(&bytes, at) == END);
    let at = at.ok_or(Broken::NoZip)?;
    let end = &bytes[at..];
    let (entries, offset) = (u16_at(end, 10), u64::from(u32_at(end, 16)));
    if entries != 0xffff && offset != 0xffff_ffff {
        return Ok(Directory { offset, entries });
    }
    let end_at = length - tail + at as u64;
    let place: [u8; 20] = match end_at.checked_sub(20) {
        Some(place) => read_at(file, place)?,
        None => return Err(Broken::NoZip),
    };
    if u32_at(&place, 0) != PLACE_OF_END_64 {
        // Exactly as many files as the short form can say.
        return Ok(Directory { offset, entries });
    }
    let end: [u8; 56] = read_at(file, u64_at(&place, 8)).map_err(|_| Broken::NoZip)?;
    if u32_at(&end, 0) != END_64 {
        return Err(Broken::NoZip);
    }
    Ok(Directory {
        offset: u64_at(&end, 48),
        entries: u64_at(&end, 32),
    })
}

/// Hands every file in the zip to `found`, one by one, so that a list of millions fills no memory.
pub fn list(
    file: &mut File,
    most: u64,
    mut found: impl FnMut(Entry) -> Result<(), Broken>,
) -> Result<(), Broken> {
    let length = file.metadata()?.len();
    let Directory { offset, entries } = directory(file, length)?;
    if entries > MOST_ENTRIES {
        return Err(Broken::TooMany);
    }
    if offset >= length && entries > 0 {
        return Err(Broken::NoZip);
    }
    file.seek(SeekFrom::Start(offset))?;
    let mut reader = BufReader::new(file);
    let (mut packed, mut unpacked) = (0_u64, 0_u64);
    for _ in 0..entries {
        let Some(entry) = next(&mut reader)? else {
            continue;
        };
        packed = packed.saturating_add(entry.packed);
        unpacked = unpacked.saturating_add(entry.size);
        // Files that lie on top of each other add up to more than there is.
        if packed > length || entry.offset >= length {
            return Err(Broken::Bomb);
        }
        let is_bomb = entry.size > SMALL && entry.size / entry.packed.max(1) > MOST_SHRUNK;
        if is_bomb || entry.size > LARGEST || unpacked > most {
            return Err(Broken::Bomb);
        }
        found(entry)?;
    }
    Ok(())
}

/// The next one of the list; `None` for a folder.
fn next(reader: &mut impl Read) -> Result<Option<Entry>, Broken> {
    let mut head = [0; 46];
    reader.read_exact(&mut head)?;
    if u32_at(&head, 0) != LISTED {
        return Err(Broken::NoZip);
    }
    let [name, extra, comment] = [28, 30, 32].map(|at| u16_at(&head, at) as usize);
    let mut rest = vec![0; name + extra + comment];
    reader.read_exact(&mut rest)?;
    let mut entry = Entry {
        name: String::from_utf8_lossy(&rest[..name]).into_owned(),
        offset: u64::from(u32_at(&head, 42)),
        packed: u64::from(u32_at(&head, 20)),
        size: u64::from(u32_at(&head, 24)),
        is_deflated: u16_at(&head, 10) == 8,
        crc: u32_at(&head, 16),
    };
    long_sizes(&mut entry, &rest[name..name + extra]);
    if entry.name.ends_with('/') {
        return Ok(None);
    }
    let is_locked = u16_at(&head, 8) & 1 == 1;
    if is_locked {
        return Err(Broken::Locked);
    }
    match u16_at(&head, 10) {
        0 | 8 => Ok(Some(entry)),
        _ => Err(Broken::Packing),
    }
}

/// Sizes that do not fit into four bytes stand in a part of their own, in this order.
fn long_sizes(entry: &mut Entry, mut extra: &[u8]) {
    const SHORT: u64 = 0xffff_ffff;
    while extra.len() >= 4 {
        let (kind, size) = (u16_at(extra, 0), u16_at(extra, 2) as usize);
        let Some(mut part) = extra.get(4..4 + size) else {
            return;
        };
        extra = &extra[4 + size..];
        if kind != 1 {
            continue;
        }
        for value in [&mut entry.size, &mut entry.packed, &mut entry.offset] {
            if *value == SHORT && part.len() >= 8 {
                *value = u64_at(part, 0);
                part = &part[8..];
            }
        }
    }
}

/// What one file holds, never more than the list said it has.
pub struct Content {
    from: Box<dyn Read + Send>,
    left: u64,
    crc: Crc,
    expected: u32,
}

impl Read for Content {
    fn read(&mut self, into: &mut [u8]) -> io::Result<usize> {
        let most = self.left.min(into.len() as u64) as usize;
        let read = self.from.read(&mut into[..most])?;
        self.left -= read as u64;
        self.crc.update(&into[..read]);
        let is_over = read == 0 && !into.is_empty();
        if is_over && (self.left > 0 || self.crc.sum() != self.expected) {
            return Err(io::Error::new(io::ErrorKind::InvalidData, "damaged"));
        }
        Ok(read)
    }
}

pub fn open(file: &File, entry: &Entry) -> io::Result<Content> {
    let mut file = file.try_clone()?;
    let head: [u8; 30] = read_at(&mut file, entry.offset)?;
    if u32_at(&head, 0) != LOCAL {
        return Err(io::Error::new(io::ErrorKind::InvalidData, "damaged"));
    }
    let skipped = 30 + u16_at(&head, 26) + u16_at(&head, 28);
    file.seek(SeekFrom::Start(entry.offset + skipped))?;
    let packed = BufReader::with_capacity(64 << 10, file).take(entry.packed);
    Ok(Content {
        from: match entry.is_deflated {
            true => Box::new(DeflateDecoder::new(packed)),
            false => Box::new(packed),
        },
        left: entry.size,
        crc: Crc::new(),
        expected: entry.crc,
    })
}
