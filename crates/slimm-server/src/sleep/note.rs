// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The files beside the database that say the server sleeps, until when, and who is waiting.
//! The first stays small however many sockets there are, because a supervisor reads it.

use std::fs::{self, File};
use std::io::{self, Write};
use std::path::{Path, PathBuf};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use super::parking::{Sleep, Standing};

const NAME: &str = "asleep.json";
const SOCKETS: &str = "asleep-sockets.json";

/// What the next server has to know. A supervisor reads the first three fields and nothing else.
#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(default)]
pub(super) struct Note {
    pub(super) slept_at: i64,
    pub(super) next_due_at: Option<i64>,
    /// What `/version` says until the next start.
    pub(super) version_answer: Option<serde_json::Value>,
    pub(super) sleep: Option<Sleep>,
    pub(super) moderation_head: Option<u64>,
    /// Durable events of the whole run, which says whether a parked socket has heard them all.
    pub(super) published: Option<u64>,
}

/// `name` in the directory of the database.
pub(super) fn beside(database_path: &str, name: &str) -> PathBuf {
    Path::new(database_path).with_file_name(name)
}

/// Leaves the note, on disk when this returns, and before it whose sockets the front door keeps
/// meanwhile: the note says that all of this sleep is there.
pub(super) fn leave(database_path: &str, note: &Note, parked: &[Standing]) -> io::Result<()> {
    let sockets = beside(database_path, SOCKETS);
    if parked.is_empty() {
        gone(fs::remove_file(sockets))?;
    } else {
        write(&sockets, &serde_json::to_vec(parked)?)?;
    }
    write(&beside(database_path, NAME), &serde_json::to_vec(note)?)
}

/// Takes the note away, if there is one, with the sockets of that sleep. A damaged file still says
/// that the server slept.
pub(super) fn take(database_path: &str) -> io::Result<Option<(Note, Vec<Standing>)>> {
    let note = take_file(&beside(database_path, NAME))?;
    let sockets = take_file(&beside(database_path, SOCKETS))?;
    Ok(note.map(|note| (read(&note), read(&sockets.unwrap_or_default()))))
}

fn read<T: Default + DeserializeOwned>(bytes: &[u8]) -> T {
    serde_json::from_slice(bytes).unwrap_or_default()
}

/// One that stays would be taken for what a later end left, although that was a crash.
fn take_file(path: &Path) -> io::Result<Option<Vec<u8>>> {
    let bytes = gone(fs::read(path).map(Some))?;
    if bytes.is_some() {
        fs::remove_file(path)?;
    }
    Ok(bytes)
}

/// `result`, where a file that is not there is as good as none.
fn gone<T: Default>(result: io::Result<T>) -> io::Result<T> {
    match result {
        Err(error) if error.kind() == io::ErrorKind::NotFound => Ok(T::default()),
        result => result,
    }
}

/// Replaces `path` whole, so that a kill or a power cut leaves the old file or the new one.
pub(super) fn write(path: &Path, bytes: &[u8]) -> io::Result<()> {
    let half = path.with_extension("part");
    let mut file = private(&half)?;
    file.write_all(bytes)?;
    file.sync_all()?;
    fs::rename(&half, path)?;
    if let Some(dir) = path.parent().filter(|dir| !dir.as_os_str().is_empty()) {
        File::open(dir)?.sync_all()?;
    }
    Ok(())
}

fn private(path: &Path) -> io::Result<File> {
    let mut options = File::options();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    options.open(path)
}

#[cfg(test)]
mod tests {
    use uuid::Uuid;

    use super::*;

    struct Folder(PathBuf);

    impl Folder {
        fn new() -> Self {
            let dir = std::env::temp_dir().join(format!("slimm-note-{}", Uuid::now_v7()));
            fs::create_dir_all(&dir).unwrap();
            Self(dir)
        }

        fn database(&self) -> String {
            self.0.join("slimm.db").to_string_lossy().into_owned()
        }
    }

    impl Drop for Folder {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    #[test]
    fn the_note_stays_small_however_many_sockets_there_are_and_both_are_taken_once() {
        let folder = Folder::new();
        let database = folder.database();
        let standing = || Standing {
            user: Uuid::now_v7(),
            device: Uuid::now_v7(),
            last_active_at: 1_800_000_000_000,
            is_told_idle: false,
            is_elsewhere: true,
            is_told_elsewhere: true,
        };
        let parked: Vec<_> = (0..5_000).map(|_| standing()).collect();
        let note = Note {
            slept_at: 1_800_000_000_000,
            next_due_at: Some(1_800_000_000_000),
            version_answer: None,
            sleep: Some(Sleep::new()),
            moderation_head: Some(u64::MAX),
            published: Some(u64::MAX),
        };
        leave(&database, &note, &parked).unwrap();
        assert!(beside(&database, NAME).metadata().unwrap().len() < 1_024);

        let (taken, sockets) = take(&database).unwrap().unwrap();
        assert_eq!(taken.next_due_at, note.next_due_at);
        assert_eq!(taken.published, note.published);
        assert_eq!(sockets, parked);
        assert!(take(&database).unwrap().is_none());

        leave(&database, &note, &parked).unwrap();
        leave(&database, &note, &[]).unwrap();
        assert!(take(&database).unwrap().unwrap().1.is_empty());
    }

    #[test]
    fn sockets_of_a_sleep_that_was_never_finished_are_thrown_away() {
        let folder = Folder::new();
        let database = folder.database();
        let sockets = beside(&database, SOCKETS);
        fs::write(&sockets, "[]").unwrap();
        assert!(take(&database).unwrap().is_none());
        assert!(!sockets.exists());
    }
}
