// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a start reads from the files here and what it notes beside them.

use std::collections::BTreeMap;
use std::io;
use std::sync::PoisonError;

use log_core::{DbFile, DiskStep, Mark, Note, Position, Record, Trust};

use super::Space;
use crate::fetch::Fetch;
use crate::notes::{self, Level, Tried};
use crate::wal::{self, HEADER, Place};

impl Space {
    /// What a start brings: SQLite has none of these files open yet. A deletion is noted here, with its number.
    pub(super) fn what_lies_here(
        &self,
        at: Position,
        record: Record,
    ) -> io::Result<(Record, Vec<u8>)> {
        match record {
            Record::Commit {
                file,
                before,
                after,
            } => {
                if let Some(bytes) = self.log_behind(&file, &before)? {
                    let record = Record::Commit {
                        file,
                        before,
                        after,
                    };
                    return Ok((record, bytes));
                }
                self.whole(file, after)
            }
            Record::Base { file, after, .. } => self.whole(file, after),
            Record::Gone { file } => {
                self.note(|runs| {
                    runs.files.remove(&file);
                    runs.gone.insert(file.clone(), at);
                })?;
                Ok((Record::Gone { file }, Vec::new()))
            }
            Record::Note { note } => {
                let mut bytes = std::fs::read(self.root.join(note.name()))?;
                if note == Note::Asleep {
                    bytes = without_name(&bytes);
                }
                Ok((Record::Note { note }, bytes))
            }
            record => Ok((record, Vec::new())),
        }
    }

    fn whole(&self, file: DbFile, after: Mark) -> io::Result<(Record, Vec<u8>)> {
        let database = self.root.join(file.as_str());
        let look = self.look();
        let found = look.found.get(&file);
        if found.is_some_and(|it| it.home.trust != Trust::Whole) {
            notes::write_anew(&database)?;
        }
        let mut bytes = std::fs::read(database)?;
        // The machine does not know the length.
        let file_len = bytes.len() as u64;
        bytes.extend(self.log_until(&file, found.map(|it| it.place))?);
        let record = Record::Base {
            file,
            file_len,
            after,
        };
        Ok((record, bytes))
    }

    /// Nobody has a database that is missing here, so the start goes on. What is left of it must not be opened.
    pub(super) fn nothing_is_half_there(&self) -> io::Result<()> {
        for file in &self.look().missing {
            let database = self.root.join(file.as_str());
            if std::fs::metadata(&database).is_ok_and(|it| it.len() > 0) {
                let why = "only a part of it is here, and nobody has the rest";
                return Err(io::Error::other(format!("{file}: {why}")));
            }
        }
        Ok(())
    }

    fn log_until(&self, file: &DbFile, place: Option<Place>) -> io::Result<Vec<u8>> {
        let end = place.map_or(0, |it| it.end);
        let log = notes::log_of(&self.root.join(file.as_str()));
        if end == 0 || !log.exists() {
            return Ok(Vec::new());
        }
        let mut log = std::fs::read(log)?;
        // A state that is folded already has a mark but no log any more.
        let whole = wal::scan(&log)
            .is_some_and(|(_, all)| all.iter().any(|commit| Some(commit.place) == place));
        log.truncate(if whole { end as usize } else { 0 });
        Ok(log)
    }

    /// Everything behind `mark`, or the whole log if `mark` belongs to the one before it.
    /// `None` if this log does not lead on from there.
    fn log_behind(&self, file: &DbFile, mark: &Mark) -> io::Result<Option<Vec<u8>>> {
        let look = self.look();
        let Some(found) = look.found.get(file) else {
            return Ok(None);
        };
        let log = self.log_until(file, Some(found.place))?;
        let Some((header, commits)) = wal::scan(&log) else {
            return Ok(None);
        };
        if wal::hex(header.salt) != mark.log {
            let follows = found.home.log_follows.as_ref() == Some(mark);
            return Ok(follows.then_some(log));
        }
        let known = commits.iter().any(|commit| commit.place.mark() == *mark);
        let known = known || mark.end == HEADER;
        Ok(known.then(|| log[mark.end as usize..].to_vec()))
    }

    pub(super) fn disk(&self, step: DiskStep) -> io::Result<()> {
        let fetch = Fetch { root: &self.root };
        match step {
            DiskStep::Level {
                run,
                version,
                files,
            } => {
                let level = Level {
                    epoch: self.settings.epoch,
                    run,
                    version: Some(version),
                };
                self.note(|runs| {
                    runs.level = level.clone();
                    runs.files = files;
                    runs.gone.clear();
                })?;
                Tried::is_over(&self.root)?;
                self.disk.is_well()?;
                let outside = self.settings.outside.as_deref();
                outside.map_or(Ok(()), |path| notes::save(path, &level))?;
                fetch.forget_replaced()
            }
            DiskStep::NoteFetching => {
                let runs = self.runs.lock().unwrap_or_else(PoisonError::into_inner);
                fetch.begin(runs.clone())
            }
            DiskStep::SetAside(files) => fetch.set_aside(&files, self.is_older),
            DiskStep::Receive { .. } => Err(io::ErrorKind::Unsupported.into()),
            DiskStep::SaveMarks { from, files } => {
                fetch.save_marks(from, &files)?;
                self.note(|runs| {
                    if self.is_older {
                        (runs.files, runs.gone) = Default::default();
                    }
                    for (file, mark) in &files {
                        match mark {
                            Some(_) => runs.files.insert(file.clone()),
                            None => runs.files.remove(file),
                        };
                        runs.gone.remove(file);
                    }
                })?;
                self.look_again(&files)
            }
            DiskStep::ClearNote => fetch.done(),
        }
    }

    /// What was fetched has to look at this start as it will at every later one.
    fn look_again(&self, files: &BTreeMap<DbFile, Option<Mark>>) -> io::Result<()> {
        let runs = self.runs.lock().unwrap_or_else(PoisonError::into_inner);
        let look = notes::look(&self.root, &runs, &self.disk)?;
        for (file, mark) in files {
            let found = look.found.get(file).map(|it| &it.home);
            let fits =
                found.map(|it| (&it.mark, it.trust)) == mark.as_ref().map(|it| (it, Trust::Whole));
            if !fits {
                let why = format!("{file} was fetched and is not what was asked for");
                return Err(io::Error::other(why));
            }
        }
        *self.look() = look;
        Ok(())
    }
}

/// The answer to "which Space is this" has its name in clear and is only for the door here. Records
/// lie beside those of other Spaces and stay longer than the key that hides everything else.
fn without_name(note: &[u8]) -> Vec<u8> {
    let Ok(serde_json::Value::Object(mut said)) = serde_json::from_slice(note) else {
        return note.to_vec();
    };
    said.remove("version_answer");
    serde_json::Value::Object(said).to_string().into_bytes()
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_sleep_note_travels_without_the_name_of_the_space() {
        let note = br#"{"next_due_at":null,"version_answer":{"name":"Chess club"},"published":17}"#;
        let sent = String::from_utf8(super::without_name(note)).unwrap();
        assert!(!sent.contains("Chess") && !sent.contains("version_answer"));
        let sent: serde_json::Value = serde_json::from_str(&sent).unwrap();
        assert_eq!(
            sent,
            serde_json::json!({"next_due_at": null, "published": 17})
        );
        assert_eq!(super::without_name(b"cut"), b"cut");
    }
}
