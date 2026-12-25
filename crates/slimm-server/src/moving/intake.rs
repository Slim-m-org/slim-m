// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Taking a pack in as it comes: each file goes to its place at once, so a pack needs its own size
//! of disk once and not twice, and after a stop it goes on where it was.

use std::fs::{File, OpenOptions};
use std::io::{self, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};

use anyhow::{Context, ensure};
use serde::{Deserialize, Serialize};

use super::tar::{self, Place};
use super::{FACTS, FORMAT, SUMS};
use crate::export::tar::BLOCK;
use crate::moving::out::Facts;

const NOTE: &str = "intake.json";
/// Small files that are read whole.
const MOST_FACTS: u64 = 64 * 1024;
const MOST_SUMS: u64 = 64 * 1024 * 1024;
/// Files checked at once. Small ones wait for the disk most of the time.
const AT_ONCE: usize = 4;

#[derive(Debug, Clone, Serialize, Deserialize)]
struct Current {
    /// `None` for a file that is not kept.
    path: Option<String>,
    size: u64,
    done: u64,
    /// Zeroes up to the next block.
    pad: u64,
}

/// How far a pack has come. Written down after each piece, and only then the piece counts.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub(super) struct Intake {
    /// Whoever sends the pack names it, so that two are never mixed.
    pub(super) pack: String,
    pub(super) bytes: u64,
    pub(super) at: u64,
    header: Vec<u8>,
    current: Option<Current>,
    is_over: bool,
}

impl Intake {
    pub(super) fn read(folder: &Path) -> Option<Self> {
        let text = std::fs::read(folder.join(NOTE)).ok()?;
        serde_json::from_slice(&text).ok()
    }

    pub(super) fn begin(folder: &Path, pack: String, bytes: u64) -> io::Result<Self> {
        match std::fs::remove_dir_all(folder) {
            Err(error) if error.kind() != io::ErrorKind::NotFound => return Err(error),
            _ => {}
        }
        for kind in [
            "data/modules",
            "data/media/attachments",
            "data/media/avatars",
        ] {
            std::fs::create_dir_all(folder.join(kind))?;
        }
        let this = Self {
            pack,
            bytes,
            ..Self::default()
        };
        this.save(folder)?;
        Ok(this)
    }

    fn save(&self, folder: &Path) -> io::Result<()> {
        let new = folder.join("intake.json.new");
        std::fs::write(&new, serde_json::to_vec(self)?)?;
        std::fs::rename(new, folder.join(NOTE))
    }

    pub(super) fn is_whole(&self) -> bool {
        self.is_over && self.at == self.bytes
    }

    /// Takes the next bytes. Blocking.
    pub(super) fn take(&mut self, folder: &Path, bytes: &[u8]) -> anyhow::Result<()> {
        ensure!(
            self.at + bytes.len() as u64 <= self.bytes,
            "the pack is longer than was said"
        );
        let mut next = self.clone();
        let mut open = None;
        next.put(folder, bytes, &mut open)?;
        next.at += bytes.len() as u64;
        next.save(folder)?;
        *self = next;
        Ok(())
    }

    fn put(
        &mut self,
        folder: &Path,
        mut bytes: &[u8],
        open: &mut Option<File>,
    ) -> anyhow::Result<()> {
        while !bytes.is_empty() {
            if self.is_over {
                ensure!(
                    bytes.iter().all(|byte| *byte == 0),
                    "the pack goes on after its end"
                );
                return Ok(());
            }
            let Some(current) = &mut self.current else {
                let (part, rest) = bytes.split_at(bytes.len().min(BLOCK - self.header.len()));
                self.header.extend_from_slice(part);
                bytes = rest;
                if self.header.len() == BLOCK {
                    let block = std::mem::take(&mut self.header);
                    let block = block.as_slice().try_into()?;
                    self.current = begun(block)?;
                    self.is_over = self.current.is_none();
                    self.settle(folder, open)?;
                }
                continue;
            };
            if current.done < current.size {
                let left = usize::try_from(current.size - current.done).unwrap_or(usize::MAX);
                let (part, rest) = bytes.split_at(bytes.len().min(left));
                if let Some(path) = &current.path {
                    let file = match open {
                        Some(file) => file,
                        None => open.insert(at(&folder.join(path), current.done)?),
                    };
                    file.write_all(part)?;
                }
                current.done += part.len() as u64;
                bytes = rest;
            } else {
                let left = usize::try_from(current.pad)?;
                let (part, rest) = bytes.split_at(bytes.len().min(left));
                current.pad -= part.len() as u64;
                bytes = rest;
            }
            self.settle(folder, open)?;
        }
        Ok(())
    }

    /// Ends the file that is whole, and makes one that is empty.
    fn settle(&mut self, folder: &Path, open: &mut Option<File>) -> anyhow::Result<()> {
        let Some(current) = &self.current else {
            return Ok(());
        };
        if current.done < current.size {
            return Ok(());
        }
        if let Some(path) = &current.path
            && current.size == 0
        {
            at(&folder.join(path), 0)?;
        }
        // On the disk for certain only once its sum is checked, which a power cut before would show.
        *open = None;
        if current.pad == 0 {
            self.current = None;
        }
        Ok(())
    }
}

fn begun(block: &[u8; BLOCK]) -> anyhow::Result<Option<Current>> {
    let Some(header) = tar::read(block)? else {
        return Ok(None);
    };
    let most = match header.name.as_str() {
        FACTS => MOST_FACTS,
        SUMS => MOST_SUMS,
        _ => u64::MAX - BLOCK as u64,
    };
    ensure!(
        header.size <= most,
        "{} in the pack is too large",
        header.name
    );
    Ok(Some(Current {
        path: match header.place {
            Place::Keep(path) => Some(path),
            Place::Skip => None,
        },
        size: header.size,
        done: 0,
        pad: header.size.next_multiple_of(BLOCK as u64) - header.size,
    }))
}

/// The file to go on writing from `done`. What was written beyond it was never noted, and goes.
fn at(path: &Path, done: u64) -> io::Result<File> {
    let mut options = OpenOptions::new();
    options.write(true).create(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600).custom_flags(libc::O_NOFOLLOW);
    }
    let mut file = options.open(path)?;
    file.set_len(done)?;
    file.seek(SeekFrom::Start(done))?;
    Ok(file)
}

/// The facts of a pack in `folder`, if it says them in a way this version reads.
pub(super) fn facts(folder: &Path) -> anyhow::Result<Facts> {
    let text = std::fs::read(folder.join(FACTS)).context("the pack does not say what it is")?;
    let facts: Facts = serde_json::from_slice(&text).context("the pack does not say what it is")?;
    ensure!(
        facts.format == FORMAT,
        "the pack has a format that this version does not know"
    );
    Ok(facts)
}

/// Every file that came has to be named in the list of sums, and has to be what it says there. Blocking.
pub(super) fn check_sums(folder: &Path) -> anyhow::Result<()> {
    let text =
        std::fs::read_to_string(folder.join(SUMS)).context("the pack has no list of sums")?;
    let mut sums = std::collections::HashMap::new();
    for line in text.lines() {
        let (sum, name) = line
            .split_once("  ")
            .context("the list of sums is damaged")?;
        sums.insert(name, sum);
    }
    let mut files = Vec::new();
    for path in files_below(folder, "data")? {
        let name = path.to_str().context("a name in the pack is not text")?;
        let sum = sums.remove(name);
        let sum = sum.with_context(|| format!("{name} is not in the list of sums"))?;
        files.push((name.to_owned(), sum));
    }
    std::thread::scope(|threads| {
        let share = files.len().div_ceil(AT_ONCE).max(1);
        let checks = files.chunks(share).map(|files| {
            threads.spawn(|| {
                files
                    .iter()
                    .try_for_each(|(name, sum)| check(folder, name, sum))
            })
        });
        let checks: Vec<_> = checks.collect();
        checks.into_iter().try_for_each(|check| {
            let checked = check.join();
            checked.map_err(|_| anyhow::anyhow!("a check of the files broke off"))?
        })
    })?;
    let missing = sums.keys().find(|name| name.starts_with("data/"));
    ensure!(missing.is_none(), "{missing:?} is missing in the pack");
    Ok(())
}

/// Whether the file is what was announced, and it is on the disk for certain once this is back.
fn check(folder: &Path, name: &str, sum: &str) -> anyhow::Result<()> {
    let file = folder.join(name);
    ensure!(
        super::pack::sha256_of(&file)? == sum,
        "{name} is not what the list of sums says. The pack is damaged"
    );
    Ok(OpenOptions::new().write(true).open(file)?.sync_data()?)
}

fn files_below(folder: &Path, name: &str) -> io::Result<Vec<PathBuf>> {
    let mut found = Vec::new();
    for entry in std::fs::read_dir(folder.join(name))? {
        let entry = entry?;
        let Ok(own) = entry.file_name().into_string() else {
            continue;
        };
        let path = format!("{name}/{own}");
        match entry.file_type()?.is_dir() {
            true => found.extend(files_below(folder, &path)?),
            false => found.push(path.into()),
        }
    }
    Ok(found)
}
