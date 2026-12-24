// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Carries the words between the machines, the sockets and the disk.

use std::collections::{BTreeMap, HashMap, VecDeque};
use std::io::{self, Write};
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::sync::{Arc, mpsc};
use std::time::{Duration, Instant};

use log_core::{
    Copy, CopyAct, CopyEvent, CopyPlace, DbFile, Entry, Epoch, FileAsk, Home, HomeAct, HomeEvent,
    HostId, LogAnswer, Moment, Numbers, Open, OpenAnswer, OpenReply, Orders, Position, Record,
    SpaceId, StoreHas, StoreSays, Stores, TAIL_LIMIT, Version,
};

mod acts;
mod give;
mod open;

use super::Fault;
use super::databases::{Databases, Lease, file_of};
use super::disk::{Disk, Job};
use super::journal::{Full, Journal, Lies};
use crate::wire::{ALIVE, ALIVE_EVERY};

pub enum Input {
    Came {
        caller: u64,
        to: UnixStream,
    },
    Open {
        caller: u64,
        open: Open,
        to: UnixStream,
    },
    Record {
        caller: u64,
        space: SpaceId,
        entry: Entry,
        bytes: Vec<u8>,
    },
    File {
        caller: u64,
        ask: FileAsk,
    },
    /// What a start asked for; `None` if exactly this state is not here.
    Give {
        caller: u64,
        id: u64,
        space: SpaceId,
        file: DbFile,
        bytes: io::Result<Option<Vec<u8>>>,
    },
    Left(u64),
    /// The journal is on disk up to these steps.
    Synced(Vec<(SpaceId, u64)>),
    Applied {
        space: SpaceId,
        n: u64,
        done: io::Result<()>,
    },
    Fault(DbFile, Fault),
    /// The line between home and copy is gone, or works again.
    Away(bool),
    Alone(u64),
    Export {
        space: SpaceId,
        only: Option<DbFile>,
        to: PathBuf,
        done: mpsc::Sender<io::Result<()>>,
    },
}

/// A step of one of the two machines of a Space.
enum Word {
    Home(HomeEvent),
    Copy(CopyEvent),
    /// The line between home and copy works again.
    LineUp,
}

struct One {
    lease: Lease,
    home: Option<Home>,
    copy: Copy,
    caller: Option<(u64, UnixStream)>,
    bytes: BTreeMap<Position, Arc<Vec<u8>>>,
    lies: BTreeMap<Position, Lies>,
    /// The Space was told that it is level.
    level: bool,
    /// What the copy says is lost.
    mute: bool,
}

pub struct Engine {
    folder: PathBuf,
    journal: Journal,
    away: Duration,
    began: Instant,
    spaces: HashMap<SpaceId, One>,
    /// Every caller hears that this thread is alive.
    lines: HashMap<u64, UnixStream>,
    faults: HashMap<DbFile, Fault>,
    numbers: Numbers,
    /// By the time they are due, then in the order they came.
    later: BTreeMap<(Instant, u64), (SpaceId, Word)>,
    count: u64,
    to_sync: mpsc::Sender<(SpaceId, u64)>,
    to_databases: mpsc::Sender<Job>,
}

const TICK: Duration = Duration::from_millis(100);
/// A Space whose line stays full for so long hangs, and it must not stop the other ones.
const FULL: Duration = Duration::from_millis(100);
/// How long a line stays broken in a test.
const BROKEN: Duration = Duration::from_millis(20);
/// A database is written and synced no more often; what comes meanwhile goes along.
const APPLY_EVERY: Duration = Duration::from_secs(1);
/// There is one copy, and it is always the same.
const SINCE: u64 = 1;

/// One that takes nothing and has nothing, so it confirms nothing either.
fn stores() -> Stores {
    Stores {
        now: 0,
        before: Vec::new(),
    }
}

/// `helps`: whether it matters that nobody else has anything, as at a start, or for a copy that lost
/// something. A copy that is only silent must be waited for, and a store that has nothing would end that.
fn no_store(helps: bool) -> StoreSays {
    if !helps {
        StoreSays::Away
    } else {
        StoreSays::Has(StoreHas::default())
    }
}

fn copy_host() -> HostId {
    HostId::new("copy").expect("a plain name")
}

impl Engine {
    pub fn new(
        folder: PathBuf,
        journal: Journal,
        away: Duration,
        back: mpsc::Sender<Input>,
    ) -> io::Result<Self> {
        let Disk {
            to_sync,
            to_databases,
        } = Disk::new(&folder, &journal, back);
        Ok(Self {
            folder,
            journal,
            away,
            began: Instant::now(),
            spaces: HashMap::new(),
            lines: HashMap::new(),
            faults: HashMap::new(),
            numbers: Numbers::default(),
            later: BTreeMap::new(),
            count: 0,
            to_sync,
            to_databases,
        })
    }

    pub fn recover(&mut self, space: SpaceId, records: Vec<Lies>) -> io::Result<()> {
        let databases = Databases::of(&self.folder, &space)?;
        let disk = databases.recover(&records)?;
        let one = One {
            lease: databases.lease()?,
            home: None,
            copy: Copy::recover(&self.numbers, space.clone(), SINCE, stores(), disk),
            caller: None,
            bytes: BTreeMap::new(),
            lies: records.into_iter().map(|it| (it.entry.at, it)).collect(),
            level: false,
            mute: false,
        };
        self.spaces.insert(space, one);
        Ok(())
    }

    fn now(&self) -> Moment {
        Moment::from_ms(self.began.elapsed().as_millis() as u64)
    }

    pub fn run(mut self, inputs: &mpsc::Receiver<Input>) {
        let mut tick = Instant::now() + TICK;
        let mut sign = Instant::now() + ALIVE_EVERY;
        loop {
            let next = self
                .later
                .keys()
                .next()
                .map_or(tick, |(due, _)| tick.min(*due));
            match inputs.recv_timeout(next.saturating_duration_since(Instant::now())) {
                Ok(input) => self.take(input),
                Err(mpsc::RecvTimeoutError::Timeout) => {}
                Err(mpsc::RecvTimeoutError::Disconnected) => return,
            }
            let now = Instant::now();
            while let Some(first) = self.later.first_entry().filter(|it| it.key().0 <= now) {
                let (space, word) = first.remove();
                self.say(&space, word);
            }
            if sign <= now {
                sign = now + ALIVE_EVERY;
                self.lines.values().for_each(show_life);
            }
            if tick <= now {
                tick = now + TICK;
                for space in self.spaces.keys().cloned().collect::<Vec<_>>() {
                    self.say(&space, Word::Home(HomeEvent::Tick));
                    self.say(&space, Word::Copy(CopyEvent::Tick));
                }
            }
        }
    }

    fn take(&mut self, input: Input) {
        match input {
            Input::Came { caller, to } => {
                let _ = to.set_write_timeout(Some(FULL));
                show_life(&to);
                self.lines.insert(caller, to);
            }
            Input::Open { caller, open, to } => {
                let space = open.space.clone();
                if let Err(err) = self.open(caller, open, to) {
                    eprintln!("copy: {space}: {err}");
                    self.hang_up(&space);
                }
            }
            Input::Record {
                caller,
                space,
                entry,
                bytes,
            } => {
                let one = self.spaces.get_mut(&space);
                let Some(one) = one.filter(|one| is_caller(one, caller)) else {
                    return;
                };
                if entry.record != Record::Settled {
                    one.bytes.insert(entry.at, Arc::new(bytes));
                }
                self.say(&space, Word::Home(HomeEvent::Record(entry)));
            }
            Input::File { caller, ask } => self.look_for(caller, ask),
            Input::Give {
                caller,
                id,
                space,
                file,
                bytes,
            } => {
                let bytes = bytes.unwrap_or_else(|err| {
                    eprintln!("copy: {space}: {file} for a start: {err}");
                    None
                });
                self.give(caller, id, (&space, &file), bytes);
            }
            Input::Left(caller) => {
                self.lines.remove(&caller);
                let left =
                    |(space, one): (&SpaceId, &One)| is_caller(one, caller).then(|| space.clone());
                if let Some(space) = self.spaces.iter().find_map(left) {
                    self.hang_up(&space);
                }
            }
            Input::Synced(steps) => {
                for (space, n) in steps {
                    self.say(&space, Word::Copy(CopyEvent::Saved(n)));
                }
            }
            Input::Applied { space, n, done } => {
                let event = match done {
                    Ok(()) => CopyEvent::Saved(n),
                    Err(err) => {
                        eprintln!("copy: {space}: the databases: {err}");
                        CopyEvent::Failed(n)
                    }
                };
                self.say_later(APPLY_EVERY, &space, Word::Copy(event));
            }
            Input::Fault(file, fault) => drop(self.faults.insert(file, fault)),
            Input::Alone(until_boot_ms) => {
                let word = opening(OpenReply::Alone { until_boot_ms }).unwrap_or_default();
                for (_, to) in self.spaces.values().filter_map(|one| one.caller.as_ref()) {
                    let _ = crate::wire::send(to, &word);
                }
            }
            Input::Away(away) => {
                for space in self.spaces.keys().cloned().collect::<Vec<_>>() {
                    if let Some(one) = self.spaces.get_mut(&space) {
                        one.mute = true;
                    }
                    let word = match away {
                        true => Word::Home(HomeEvent::Down(copy_host())),
                        false => Word::LineUp,
                    };
                    self.say(&space, word);
                }
            }
            Input::Export {
                space,
                only,
                to,
                done,
            } => {
                let one = self.spaces.get(&space);
                let records = one.map(|one| one.lies.values().cloned().collect());
                let _ = self.to_databases.send(Job::Export {
                    space,
                    records: records.unwrap_or_default(),
                    only,
                    to,
                    done,
                });
            }
        }
    }

    fn hang_up(&mut self, space: &SpaceId) {
        let caller = self.spaces.get_mut(space).and_then(|one| one.caller.take());
        if let Some((_, socket)) = caller {
            let _ = socket.shutdown(Shutdown::Both);
            self.say(space, Word::Home(HomeEvent::SpaceGone));
        }
    }

    fn say_later(&mut self, wait: Duration, space: &SpaceId, word: Word) {
        self.count += 1;
        let due = (Instant::now() + wait, self.count);
        self.later.insert(due, (space.clone(), word));
    }

    fn say(&mut self, space: &SpaceId, word: Word) {
        let mut words = VecDeque::from([word]);
        while let Some(word) = words.pop_front() {
            let now = self.now();
            let Some(one) = self.spaces.get_mut(space) else {
                return;
            };
            match word {
                Word::LineUp => {
                    one.mute = false;
                    words.push_back(Word::Home(HomeEvent::Up(copy_host())));
                }
                Word::Home(event) => {
                    let acts = one.home.as_mut().map(|home| home.step(now, event));
                    words.extend(self.home_acts(space, acts.unwrap_or_default()));
                }
                Word::Copy(event) => {
                    let acts = one.copy.step(now, event);
                    words.extend(self.copy_acts(space, acts, None));
                }
            }
        }
    }
}

fn show_life(mut to: &UnixStream) {
    if to.write_all(&ALIVE).is_err() {
        let _ = to.shutdown(Shutdown::Both);
    }
}

fn is_caller(one: &One, caller: u64) -> bool {
    one.caller.as_ref().is_some_and(|(it, _)| *it == caller)
}

fn opening(reply: OpenReply) -> io::Result<Vec<u8>> {
    let v = Version::default();
    crate::wire::head(&OpenAnswer { v, reply })
}
