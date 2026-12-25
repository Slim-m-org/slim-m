// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The two threads that wait for the disk of a copy: one syncs the journal, one owns the databases.

use std::io;
use std::path::{Path, PathBuf};
use std::sync::mpsc;

use log_core::{DbFile, Mark, SpaceId, Standing};

use super::databases::Databases;
use super::engine::Input;
use super::journal::{Journal, Lies};

/// For the thread that owns the databases.
pub enum Job {
    Apply {
        space: SpaceId,
        n: u64,
        entries: Vec<Lies>,
        state: Box<Standing>,
    },
    Export {
        space: SpaceId,
        records: Vec<Lies>,
        only: Option<DbFile>,
        to: PathBuf,
        done: mpsc::Sender<io::Result<()>>,
    },
    Give {
        caller: u64,
        id: u64,
        space: SpaceId,
        records: Vec<Lies>,
        file: DbFile,
        mark: Mark,
    },
}

pub struct Disk {
    pub to_sync: mpsc::Sender<(SpaceId, u64)>,
    pub to_databases: mpsc::Sender<Job>,
}

impl Disk {
    pub fn new(folder: &Path, journal: &Journal, back: mpsc::Sender<Input>) -> Self {
        let (to_sync, wait) = mpsc::channel::<(SpaceId, u64)>();
        let file = journal.file();
        std::thread::spawn({
            let back = back.clone();
            move || {
                while let Ok(first) = wait.recv() {
                    // One sync for everything that came during the last one.
                    let steps: Vec<_> = std::iter::once(first).chain(wait.try_iter()).collect();
                    if let Err(err) = file.sync_data() {
                        // Nobody knows what the disk has, so nothing is confirmed any more.
                        eprintln!("copy: the journal could not be synced: {err}");
                        std::process::abort();
                    }
                    if back.send(Input::Synced(steps)).is_err() {
                        return;
                    }
                }
            }
        });
        let (to_databases, jobs) = mpsc::channel();
        let root = folder.to_owned();
        std::thread::spawn(move || {
            for job in jobs {
                do_job(&root, job, &back);
            }
        });
        Self {
            to_sync,
            to_databases,
        }
    }
}

fn do_job(root: &Path, job: Job, back: &mpsc::Sender<Input>) {
    match job {
        Job::Apply {
            space,
            n,
            entries,
            state,
        } => {
            let databases = Databases::of(root, &space);
            let done = databases.and_then(|it| it.apply(&entries, *state));
            let _ = back.send(Input::Applied { space, n, done });
        }
        Job::Export {
            space,
            records,
            only,
            to,
            done,
        } => {
            let databases = Databases::of(root, &space);
            let records = || Ok(records);
            let it = databases.and_then(|it| it.export(records, only.as_ref(), &to));
            let _ = done.send(it.map(drop));
        }
        Job::Give {
            caller,
            id,
            space,
            records,
            file,
            mark,
        } => {
            let databases = Databases::of(root, &space);
            let records = || Ok(records);
            let bytes = databases.and_then(|it| it.exactly(records, &file, &mark));
            let _ = back.send(Input::Give {
                caller,
                id,
                space,
                file,
                bytes,
            });
        }
    }
}
