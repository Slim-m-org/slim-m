// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Databases for a start whose own ones are older, missing or not trusted.

use std::io::{self, Write};
use std::os::unix::net::UnixStream;
use std::time::Duration;

use log_core::{DbFile, FileAnswer, FileAsk, FileReply, FileSay, SpaceId, Version};

use super::{Engine, FULL, is_caller};
use crate::copy::Fault;
use crate::copy::disk::Job;

/// How long a home may read nothing: it must not stop the other Spaces.
const PATIENCE: Duration = Duration::from_secs(10);

impl Engine {
    /// It gets what the plan of this start named, or nothing.
    pub(super) fn look_for(&mut self, caller: u64, ask: FileAsk) {
        let FileAsk { space, id, ask, .. } = ask;
        let one = self.spaces.get(&space);
        let Some(one) = one.filter(|one| is_caller(one, caller)) else {
            return;
        };
        let FileSay::Database { file, mark, from } = ask else {
            // Uploaded files need a store.
            return self.hang_up(&space);
        };
        let home = one.home.as_ref();
        if home.is_none_or(|home| home.fetches(&file, &mark, from).is_empty()) {
            return self.give(caller, id, (&space, &file), None);
        }
        let _ = self.to_databases.send(Job::Give {
            caller,
            id,
            records: one.lies.values().cloned().collect(),
            space,
            file,
            mark,
        });
    }

    pub(super) fn give(
        &mut self,
        caller: u64,
        id: u64,
        (space, file): (&SpaceId, &DbFile),
        bytes: Option<Vec<u8>>,
    ) {
        let one = self.spaces.get(space).and_then(|one| one.caller.as_ref());
        let Some((_, to)) = one.filter(|(it, _)| *it == caller) else {
            return;
        };
        if let Err(err) = self.write_file(to, id, file, bytes) {
            eprintln!("copy: {space}: {file} did not get to its home: {err}");
            self.hang_up(space);
        }
    }

    fn write_file(
        &self,
        mut to: &UnixStream,
        id: u64,
        file: &DbFile,
        bytes: Option<Vec<u8>>,
    ) -> io::Result<()> {
        let fault = self.faults.get(file).copied().unwrap_or_default();
        let Some(bytes) = bytes.filter(|_| fault != Fault::Missing) else {
            let (v, answer) = (Version::default(), FileReply::Missing);
            return to.write_all(&crate::wire::head(&FileAnswer { v, id, answer })?);
        };
        let mut answer = crate::wire::file(id, &bytes)?;
        if fault == Fault::Wrong {
            answer.last_mut().into_iter().for_each(|byte| *byte ^= 1);
        }
        to.set_write_timeout(Some(PATIENCE))?;
        if fault == Fault::Cut {
            to.write_all(&answer[..answer.len() / 2])?;
            return Err(io::ErrorKind::BrokenPipe.into());
        }
        to.write_all(&answer)?;
        to.set_write_timeout(Some(FULL))
    }
}
