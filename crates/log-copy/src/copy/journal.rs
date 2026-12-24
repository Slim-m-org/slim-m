// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every record of every Space in the order they came, in files that are deleted once nobody needs
//! a record of them any more.

use std::fs::{self, File, OpenOptions};
use std::io::{self, BufReader, Read};
use std::os::unix::fs::FileExt;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use log_core::{Entry, Millis, Position, Record, SpaceId};
use serde::{Deserialize, Serialize};

use crate::wire::{head, read_head};

/// Before the `len` raw bytes of a record.
#[derive(Debug, Serialize, Deserialize)]
struct Head {
    space: SpaceId,
    at: Position,
    record: Record,
    settled: Option<Position>,
    len: u64,
    crc: u32,
    #[serde(default)]
    sent: Millis,
}

/// A record on its way to the disk or to somebody else.
#[derive(Debug, Clone)]
pub struct Full {
    pub entry: Entry,
    /// The home's clock.
    pub sent: Millis,
    pub bytes: Arc<Vec<u8>>,
}

/// A record and where its bytes begin.
#[derive(Debug, Clone)]
pub struct Lies {
    pub entry: Entry,
    pub sent: Millis,
    file: Arc<File>,
    offset: u64,
}

impl Lies {
    pub fn new(entry: Entry, sent: Millis, file: Arc<File>, offset: u64) -> Self {
        Self {
            entry,
            sent,
            file,
            offset,
        }
    }

    pub fn bytes(&self) -> io::Result<Vec<u8>> {
        let mut bytes = vec![0; self.entry.len as usize];
        self.file.read_exact_at(&mut bytes, self.offset)?;
        Ok(bytes)
    }
}

/// A place in the journal. What a Space had before it was forgotten here lies below one.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
pub struct Place {
    part: u64,
    offset: u64,
}

pub struct Journal {
    folder: PathBuf,
    /// A new file begins behind so many bytes.
    limit: u64,
    /// Finished files, the oldest first.
    old: Vec<(u64, Arc<File>)>,
    file: Arc<File>,
    end: Place,
}

/// A record of whom, and where in the journal it begins.
pub type Found = (SpaceId, Place, Lies);

const NAME: &str = "journal-";

fn name(part: u64) -> String {
    format!("{NAME}{part:020}")
}

/// The numbers of the files, the oldest first.
fn parts(folder: &Path) -> io::Result<Vec<u64>> {
    let mut parts = Vec::new();
    for entry in fs::read_dir(folder)? {
        let name = entry?.file_name().to_string_lossy().into_owned();
        parts.extend(
            name.strip_prefix(NAME)
                .and_then(|it| it.parse::<u64>().ok()),
        );
    }
    parts.sort_unstable();
    Ok(parts)
}

fn open(path: &Path) -> io::Result<File> {
    let mut options = OpenOptions::new();
    let options = options.read(true).write(true).create(true).truncate(false);
    options.open(path)
}

impl Journal {
    /// What stands behind the last whole record was never confirmed and is cut off.
    pub fn open(folder: &Path, limit: u64) -> io::Result<(Self, Vec<Found>)> {
        let mut numbers = parts(folder)?;
        let last = numbers.pop().unwrap_or(1);
        let (mut old, mut records) = (Vec::new(), Vec::new());
        for part in numbers {
            let file = Arc::new(open(&folder.join(name(part)))?);
            records.extend(scan(&file, part)?.0);
            old.push((part, file));
        }
        let file = Arc::new(open(&folder.join(name(last)))?);
        let (found, end) = scan(&file, last)?;
        records.extend(found);
        file.set_len(end)?;
        file.sync_all()?;
        File::open(folder)?.sync_all()?;
        let end = Place {
            part: last,
            offset: end,
        };
        let journal = Self {
            folder: folder.to_owned(),
            limit,
            old,
            file,
            end,
        };
        Ok((journal, records))
    }

    pub fn file(&self) -> Arc<File> {
        Arc::clone(&self.file)
    }

    /// Where the next record begins.
    pub fn end(&self) -> Place {
        self.end
    }

    /// Written, not synced. All or none of them.
    pub fn add(&mut self, space: &SpaceId, records: Vec<Full>) -> io::Result<Vec<Lies>> {
        if self.end.offset >= self.limit {
            self.begin_another()?;
        }
        let (mut all, mut lie) = (Vec::new(), Vec::new());
        for Full { entry, sent, bytes } in records {
            let about = Head {
                space: space.clone(),
                at: entry.at,
                record: entry.record.clone(),
                settled: entry.settled,
                len: bytes.len() as u64,
                crc: crc32c::crc32c(&bytes),
                sent,
            };
            all.extend(head(&about)?);
            lie.push(Lies {
                entry,
                sent,
                file: self.file(),
                offset: self.end.offset + all.len() as u64,
            });
            all.extend_from_slice(&bytes);
        }
        if let Err(err) = self.file.write_all_at(&all, self.end.offset) {
            self.file.set_len(self.end.offset)?;
            return Err(err);
        }
        self.end.offset += all.len() as u64;
        Ok(lie)
    }

    fn begin_another(&mut self) -> io::Result<()> {
        self.file.sync_all()?;
        let part = self.end.part + 1;
        let file = Arc::new(open(&self.folder.join(name(part)))?);
        File::open(&self.folder)?.sync_all()?;
        let old = std::mem::replace(&mut self.file, file);
        self.old.push((self.end.part, old));
        self.end = Place { part, offset: 0 };
        Ok(())
    }

    /// What is written from now on lies in no part with what is there already. Says its number.
    pub fn begin_part(&mut self) -> io::Result<u64> {
        if self.end.offset > 0 {
            self.begin_another()?;
        }
        Ok(self.end.part)
    }

    pub fn oldest(&self) -> u64 {
        self.old.first().map_or(self.end.part, |(part, _)| *part)
    }

    /// Deletes the finished files of which no record is known any more.
    pub fn sweep(&mut self) -> io::Result<()> {
        let folder = &self.folder;
        let mut done = Ok(());
        self.old.retain(|(part, file)| {
            let is_used = Arc::strong_count(file) > 1;
            if !is_used && done.is_ok() {
                done = fs::remove_file(folder.join(name(*part)));
            }
            is_used
        });
        done
    }
}

/// The records of a journal that somebody else may still write.
pub fn read(folder: &Path) -> io::Result<Vec<Found>> {
    let mut records = Vec::new();
    for part in parts(folder)? {
        let file = Arc::new(File::open(folder.join(name(part)))?);
        records.extend(scan(&file, part)?.0);
    }
    Ok(records)
}

/// Every whole record, and where the last one ends.
fn scan(file: &Arc<File>, part: u64) -> io::Result<(Vec<Found>, u64)> {
    let mut from = BufReader::with_capacity(1 << 20, &**file);
    let (mut records, mut end) = (Vec::new(), 0);
    loop {
        let mut size = [0; 4];
        if from.read_exact(&mut size).is_err() {
            return Ok((records, end));
        }
        let len = u32::from_be_bytes(size) as usize;
        let mut text = size.to_vec();
        text.resize(4 + len.min(1 << 16), 0);
        if from.read_exact(&mut text[4..]).is_err() {
            return Ok((records, end));
        }
        let Ok(Some((head, _))) = read_head::<Head>(&text) else {
            return Ok((records, end));
        };
        let mut bytes = Vec::new();
        let read = from.by_ref().take(head.len).read_to_end(&mut bytes)?;
        if read as u64 != head.len || crc32c::crc32c(&bytes) != head.crc {
            return Ok((records, end));
        }
        let lies = Lies {
            entry: Entry {
                at: head.at,
                record: head.record,
                len: head.len,
                settled: head.settled,
            },
            sent: head.sent,
            file: Arc::clone(file),
            offset: end + text.len() as u64,
        };
        let place = Place { part, offset: end };
        end = lies.offset + head.len;
        records.push((head.space, place, lies));
    }
}
