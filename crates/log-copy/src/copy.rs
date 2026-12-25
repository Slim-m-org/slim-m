// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A small second place for tests and measurements: the copier of a home and one copy in the same
//! process, without a store. What counts as safe is decided by `Home` and `Copy` of `log-core`.
//!
//! One thread owns all machines. Another one syncs the journal, a third one writes the databases.

pub mod databases;
mod disk;
mod engine;
pub mod journal;

use std::collections::{BTreeMap, HashMap};
use std::io;
use std::net::Shutdown;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::time::Duration;

use log_core::{DbFile, Entry, Parts, SpaceId, SpaceToCopier};

use databases::Databases;
use engine::{Engine, Input};
use journal::Lies;

use crate::fetch::Fetch;
use crate::notes::{self, Runs};
use crate::wal;

/// How long a Space may take between two pieces of what it sends; one that hangs harms nobody here.
const PAUSE: Duration = Duration::from_secs(3600);

/// What a test makes the copy do with the next records of a file.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Fault {
    #[default]
    None,
    Late(Duration),
    /// Writes, but the line to the home ends before the answer.
    Silent,
    /// The line ends before the record arrives.
    Deaf,
    /// No room.
    Fails,
    /// What a start asks for does not come: it is not there, a byte is wrong, or the line ends in the middle.
    Missing,
    Wrong,
    Cut,
}

pub struct Copy {
    to_engine: Mutex<mpsc::Sender<Input>>,
    callers: AtomicU64,
}

/// Everything of one Space as a home would take it over, from the folder of a copy that runs or not.
pub fn export(folder: &Path, space: &SpaceId, to: &Path) -> io::Result<()> {
    let records = || {
        let records = journal::read(folder)?.into_iter();
        let records = records.filter(|(of, ..)| of == space);
        Ok(records.map(|(.., lies)| lies).collect())
    };
    Databases::of(folder, space)?.export(records, None, to)?;
    Ok(())
}

/// [`export`] into the folder of a home, and its run noted as level in both places.
/// What lay there is set aside first; if this is cut off, the next start puts it back.
pub fn place(folder: &Path, space: &SpaceId, to: &Path, outside: &Path) -> io::Result<()> {
    // A machine that never had this Space has no folder for it.
    std::fs::create_dir_all(to)?;
    let fetch = Fetch { root: to };
    fetch.begin(fetch.put_back()?)?;
    fetch.set_aside(&BTreeMap::new(), true)?;
    export(folder, space, to)?;
    fetch.done()?;
    notes::save(outside, &Runs::read(to)?.level)
}

impl Copy {
    /// `away` is added to each answer of the copy, as if its machine were so far away.
    pub fn new(folder: impl Into<PathBuf>, away: Duration) -> io::Result<Arc<Self>> {
        let folder = folder.into();
        std::fs::create_dir_all(&folder)?;
        let (journal, records) = journal::Journal::open(&folder, u64::MAX)?;
        let mut spaces: HashMap<SpaceId, Vec<Lies>> = HashMap::new();
        for (space, _, lies) in records {
            spaces.entry(space).or_default().push(lies);
        }
        let (to_engine, inputs) = mpsc::channel();
        let mut engine = Engine::new(folder, journal, away, to_engine.clone())?;
        for (space, records) in spaces {
            engine.recover(space, records)?;
        }
        std::thread::spawn(move || engine.run(&inputs));
        Ok(Arc::new(Self {
            to_engine: Mutex::new(to_engine),
            callers: AtomicU64::new(0),
        }))
    }

    fn engine(&self) -> mpsc::Sender<Input> {
        let engine = self.to_engine.lock();
        engine
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    pub fn fault(&self, file: &DbFile, fault: Fault) {
        let _ = self.engine().send(Input::Fault(file.clone(), fault));
    }

    /// As [`export`], also while it runs, and `only` one file if one is named.
    pub fn export(&self, space: &SpaceId, only: Option<&DbFile>, to: &Path) -> io::Result<()> {
        let (done, wait) = mpsc::channel();
        let asked = Input::Export {
            space: space.clone(),
            only: only.cloned(),
            to: to.to_owned(),
            done,
        };
        self.engine().send(asked).map_err(io::Error::other)?;
        wait.recv().map_err(io::Error::other)?
    }

    /// The copy cannot be reached until this is called with `false`.
    pub fn away(&self, away: bool) {
        let _ = self.engine().send(Input::Away(away));
    }

    /// What a copier says to a Space without a second place, until then on the clock of [`crate::wire::boot_ms`].
    pub fn alone(&self, until_boot_ms: u64) {
        let _ = self.engine().send(Input::Alone(until_boot_ms));
    }

    pub fn listen(self: &Arc<Self>, socket: &Path) -> io::Result<()> {
        let listener = UnixListener::bind(socket)?;
        let copy = Arc::clone(self);
        std::thread::spawn(move || {
            for socket in listener.incoming().flatten() {
                let caller = copy.callers.fetch_add(1, Ordering::Relaxed);
                let engine = copy.engine();
                std::thread::spawn(move || {
                    if let Err(err) = serve(caller, &socket, &engine)
                        && err.kind() != io::ErrorKind::UnexpectedEof
                    {
                        eprintln!("copy: {err}");
                    }
                    let _ = socket.shutdown(Shutdown::Both);
                    let _ = engine.send(Input::Left(caller));
                });
            }
        });
        Ok(())
    }
}

/// Reads one Space's connection until it ends.
fn serve(caller: u64, socket: &UnixStream, engine: &mpsc::Sender<Input>) -> io::Result<()> {
    let mut from = crate::wire::Incoming::new(socket.try_clone()?);
    let to = socket.try_clone()?;
    let came = engine.send(Input::Came { caller, to });
    came.map_err(io::Error::other)?;
    let mut parts = Parts::default();
    let mut bytes = Vec::new();
    loop {
        let Some(message) = from.message(PAUSE)? else {
            continue;
        };
        let input = match message {
            SpaceToCopier::Open(open) => {
                let to = socket.try_clone()?;
                Input::Open { caller, open, to }
            }
            SpaceToCopier::Log(frame) => {
                let part = from.raw(frame.part_len()?, PAUSE)?;
                if frame.offset == 0 {
                    bytes.clear();
                }
                bytes.extend_from_slice(&part);
                let entry: Option<Entry> = parts
                    .take(&frame)
                    .ok()
                    .filter(|_| crc32c::crc32c(&part) == frame.crc)
                    .ok_or_else(|| io::Error::other("a part does not fit"))?;
                let Some(entry) = entry else { continue };
                if !wal::belongs(&entry.record, &bytes)? {
                    let why = format!("{}: the bytes do not lead to their mark", entry.at);
                    return Err(io::Error::other(why));
                }
                Input::Record {
                    caller,
                    space: frame.space,
                    entry,
                    bytes: std::mem::take(&mut bytes),
                }
            }
            SpaceToCopier::File(ask) => Input::File { caller, ask },
        };
        engine.send(input).map_err(io::Error::other)?;
    }
}
