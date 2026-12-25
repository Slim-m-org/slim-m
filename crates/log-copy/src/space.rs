// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One run of a Space. What happens when is decided by `log_core::Space`; this does what it asks for.

mod files;
mod room;

use std::collections::{BTreeMap, VecDeque};
use std::io;
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use log_core::{
    CopierToSpace, DbFile, DiskStep, Epoch, FileAsk, FileSay, Mark, Moment, Note, OpenReply,
    Position, Record, Run, RunStart, ServerVersion, SpaceAct, SpaceEvent, SpaceId, Trust, Version,
    Why,
};

use crate::fetch::Fetch;
use crate::notes::{self, DiskNote, Level, Look, Runs, Tried};
use crate::trace;
use crate::wal::Place;
use crate::wire::{Incoming, LOST_AFTER, boot_ms, head, receive_file, send, send_record};

/// How long one look for the mark of a Space without a second place lasts, and how long a commit of it
/// may be answered from the disk here while an older one is nowhere else.
pub const LASTS_MS: u64 = 10_000;

#[derive(Debug, Clone)]
pub struct Settings {
    pub socket: PathBuf,
    pub space: SpaceId,
    /// Raised by whoever decides which host is the home.
    pub epoch: Epoch,
    /// Grows with every start on whichever host. Missing: counted in a file beside the databases.
    pub run: Option<Run>,
    /// A note outside of the folder that says which run was level last. If it is a later one than
    /// the folder says, somebody put back an older folder.
    pub outside: Option<PathBuf>,
    pub version: ServerVersion,
    /// This run only tries its version: nothing of it counts before a normal run follows it.
    pub trial: bool,
    /// How long a start waits for the second place. A commit waits without an end.
    pub start: Duration,
}

/// A record as it was or will be sent, and since when it is here.
type Waiting = (Option<Record>, Arc<Vec<u8>>, u64);

struct State {
    machine: log_core::Space,
    /// Missing while there is no connection.
    out: Option<UnixStream>,
    /// The records that wait.
    bytes: BTreeMap<Position, Waiting>,
    settled: Option<Position>,
    reads: bool,
    ended: Option<String>,
    asleep: bool,
    /// Until then on the clock of [`wire::boot_ms`] a commit waits only for the disk here.
    alone_until: u64,
    /// The start waits for these.
    wanted: Option<Wanted>,
    /// The level note of a start that is read from already.
    beside: Option<(u64, DiskStep)>,
}

impl State {
    /// A store that can be asked for the mark may still take nothing, so the oldest one that waits counts too.
    fn may_answer_alone(&self) -> bool {
        let oldest = self.bytes.first_key_value().map(|(_, (.., since))| *since);
        let until = oldest.map_or(self.alone_until, |since| {
            self.alone_until.min(since + LASTS_MS)
        });
        until > boot_ms()
    }
}

struct Wanted {
    n: u64,
    from: Position,
    files: BTreeMap<DbFile, Option<Mark>>,
}

pub struct Space {
    root: PathBuf,
    settings: Settings,
    began: Instant,
    look: Mutex<Look>,
    /// The folder is one from before the last level run, so nothing in it counts.
    is_older: bool,
    runs: Mutex<Runs>,
    disk: DiskNote,
    state: Mutex<State>,
    news: Condvar,
    refuses: AtomicBool,
    /// The level note is on the disk.
    serves: AtomicBool,
}

/// The exit status when this process must not write another byte.
pub const ENDED: i32 = 70;

/// The exit status when the copier asked for every database anew. The keeper does not count it as a crash.
pub const BEGINS_ANEW: i32 = 71;

pub fn end_process(why: &str) -> ! {
    end_with(ENDED, why)
}

fn end_with(status: i32, why: &str) -> ! {
    unsafe extern "C" {
        fn _exit(status: i32) -> !;
    }
    say!("log-copy: {why}; ending the process");
    // SAFETY: always sound. `exit` would run handlers and close databases, which writes.
    unsafe { _exit(status) }
}

/// Between two tries to reach the copier, which is a process on the same machine.
const AGAIN: Duration = Duration::from_millis(20);
const TICK: Duration = Duration::from_millis(500);

impl Space {
    /// Returns when the second place has every state that lies here, and which states these are.
    pub fn start(
        root: &Path,
        settings: Settings,
    ) -> io::Result<(Arc<Self>, BTreeMap<DbFile, Place>)> {
        trace::now("the start of the second place begins");
        let runs = Fetch { root }.put_back()?;
        let outside = settings.outside.as_deref().map(notes::read::<Level>);
        let outside = outside.transpose()?.flatten().unwrap_or_default();
        let is_older = (runs.level.epoch, runs.level.run) < (outside.epoch, outside.run);
        let next = runs.last.max(outside.run) + 1;
        let run = settings.run.unwrap_or(next);
        let runs = Runs { last: run, ..runs };
        // Whoever gives the number has noted it already.
        if settings.run.is_none() {
            runs.save(root)?;
        }
        let (disk, failed) = DiskNote::open(root)?;
        let mut look = if is_older {
            Look::default()
        } else {
            notes::look(root, &runs, &disk)?
        };
        for it in look.found.values_mut().filter(|_| failed) {
            it.home.trust = Trust::Touched;
        }
        let tried = Tried::begin(root, &settings.version, settings.trial, &look)?;
        let (tried, is_believed) = tried;
        if settings.trial && !is_believed {
            return Err(io::Error::other(
                "the files here are those of another trial",
            ));
        }
        for it in look.found.values_mut().filter(|_| !is_believed) {
            it.home.trust = Trust::Unproven;
        }
        let at_home = |(file, it): (&DbFile, &notes::Found)| (file.clone(), it.home.clone());
        let machine = log_core::Space::new(RunStart {
            space: settings.space.clone(),
            epoch: settings.epoch,
            run,
            version: settings.version.clone(),
            trial: settings.trial,
            before_trial: tried.map(|it| it.before),
            // A cut-off old home may count higher than the epoch after it.
            level: if is_older {
                outside.run
            } else {
                runs.level.run
            },
            files: (!is_older).then(|| look.found.iter().map(at_home).collect()),
            gone: runs.gone.clone(),
            missing: look.missing.clone(),
        });
        let space = Arc::new(Self {
            root: root.to_owned(),
            settings,
            began: Instant::now(),
            look: Mutex::new(look),
            is_older,
            runs: Mutex::new(runs),
            disk,
            state: Mutex::new(State {
                machine,
                out: None,
                bytes: BTreeMap::new(),
                settled: None,
                reads: false,
                ended: None,
                asleep: false,
                alone_until: 0,
                wanted: None,
                beside: None,
            }),
            news: Condvar::new(),
            refuses: AtomicBool::new(false),
            serves: AtomicBool::new(false),
        });
        let mut end = Instant::now() + space.settings.start;
        let mut from = space.connect(Some(end))?;
        trace::now("the copier gives a sign of life");
        while !space.lock().reads {
            let left = end.saturating_duration_since(Instant::now());
            let message = from.message(left.min(TICK))?;
            space.hear(message);
            if let Some(why) = &space.lock().ended {
                let why = format!("this start came to an end: {why}");
                return Err(io::Error::other(why));
            }
            let wanted = space.lock().wanted.take();
            if let Some(wanted) = wanted {
                space.receive(&mut from, wanted)?;
                end = Instant::now() + space.settings.start;
            } else if left.is_zero() {
                let why = "no second place in time";
                return Err(io::Error::new(io::ErrorKind::TimedOut, why));
            }
        }
        trace::now("level");
        std::thread::Builder::new().name("log-copy".into()).spawn({
            let space = Arc::clone(&space);
            move || space.listen(from)
        })?;
        let beside = space.lock().beside.take();
        if let Some((n, step)) = beside {
            let space = Arc::clone(&space);
            // Until then nothing is written here, and what is there can be read.
            let note = move || match room::once_there_is_room(|| space.disk(step.clone())) {
                Ok(()) => space.step(&mut space.lock(), SpaceEvent::Saved(n)),
                Err(err) => end_process(&format!("the note of a start: {err}")),
            };
            std::thread::Builder::new()
                .name("log-copy-note".into())
                .spawn(note)?;
        }
        let look = space.look();
        let places = look.found.iter();
        let places = places.map(|(file, it)| (file.clone(), it.place)).collect();
        drop(look);
        Ok((space, places))
    }

    /// If one of them does not come, this start is over, and the next one undoes the fetch.
    fn receive(&self, from: &mut Incoming, wanted: Wanted) -> io::Result<()> {
        let files = wanted.files.into_iter();
        let files = files.filter_map(|(file, mark)| Some((file, mark?)));
        for (id, (file, mark)) in (1..).zip(files) {
            let ask = FileAsk {
                v: Version::default(),
                space: self.settings.space.clone(),
                id,
                ask: FileSay::Database {
                    file: file.clone(),
                    mark,
                    from: wanted.from,
                },
            };
            self.write(&self.lock(), &head(&ask)?);
            let heard = |message| {
                self.hear(Some(message));
                let ended = self.lock().ended.clone();
                ended.map_or(Ok(()), |why| Err(io::Error::other(why)))
            };
            let arrive =
                |to: &mut std::fs::File| receive_file(from, id, self.settings.start, to, heard);
            let fetch = Fetch { root: &self.root };
            fetch.receive(&file, arrive).map_err(|err| {
                let why = format!("{file} could not be fetched: {err}");
                io::Error::new(err.kind(), why)
            })?;
        }
        self.step(&mut self.lock(), SpaceEvent::Saved(wanted.n));
        Ok(())
    }

    fn look(&self) -> MutexGuard<'_, Look> {
        self.look.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Tries until `end`, or for ever. Then the time without a copier counts too.
    fn connect(&self, end: Option<Instant>) -> io::Result<Incoming> {
        loop {
            match self.reach(end.is_none()) {
                Ok(from) => {
                    let out = from.socket().try_clone()?;
                    let mut state = self.lock();
                    state.out = Some(out);
                    self.step(&mut state, SpaceEvent::Connected);
                    return Ok(from);
                }
                Err(err) if end.is_some_and(|end| Instant::now() > end) => return Err(err),
                Err(_) => {
                    if end.is_none() {
                        self.hear(None);
                    }
                    std::thread::sleep(AGAIN);
                }
            }
        }
    }

    /// The system also connects to a process that hangs, so nothing is sent before a sign of life.
    fn reach(&self, ticks: bool) -> io::Result<Incoming> {
        let line = UnixStream::connect(&self.settings.socket)?;
        let mut from = Incoming::new(line);
        while !from.has_begun(TICK)? {
            if from.quiet() >= LOST_AFTER {
                return Err(io::Error::new(
                    io::ErrorKind::TimedOut,
                    "the copier gives no sign of life",
                ));
            }
            if ticks {
                self.hear(None);
            }
        }
        Ok(from)
    }

    fn listen(&self, mut from: Incoming) {
        loop {
            match from.message(TICK) {
                Ok(message) if message.is_some() || from.quiet() < LOST_AFTER => self.hear(message),
                _ => {
                    let _ = from.socket().shutdown(Shutdown::Both);
                    {
                        let mut state = self.lock();
                        state.out = None;
                        self.step(&mut state, SpaceEvent::Lost);
                    }
                    std::thread::sleep(AGAIN);
                    from = self
                        .connect(None)
                        .unwrap_or_else(|err| end_process(&format!("no connection: {err}")));
                }
            }
        }
    }

    fn hear(&self, message: Option<CopierToSpace>) {
        if let Some(CopierToSpace::Open(answer)) = &message
            && let OpenReply::Alone { until_boot_ms } = answer.reply
        {
            self.lock().alone_until = until_boot_ms;
            self.news.notify_all();
            return;
        }
        let event = match message {
            Some(CopierToSpace::Log(answer)) => SpaceEvent::Reply(answer.reply),
            Some(CopierToSpace::Open(answer)) => SpaceEvent::Opening(answer.reply),
            Some(CopierToSpace::File(_)) | None => SpaceEvent::Tick { busy: false },
        };
        self.step(&mut self.lock(), event);
    }

    fn step(&self, state: &mut State, event: SpaceEvent) {
        self.step_with(state, event, Vec::new());
    }

    /// `bytes` belong to the record that this event makes.
    fn step_with(&self, state: &mut State, event: SpaceEvent, bytes: Vec<u8>) {
        let mut acts = VecDeque::from(state.machine.step(self.now(), event));
        if let Some(at) = state.machine.last_waiting().filter(|_| !bytes.is_empty()) {
            state.bytes.insert(at, (None, Arc::new(bytes), boot_ms()));
        }
        while let Some(act) = acts.pop_front() {
            match self.act(state, act) {
                Ok(None) => {}
                Ok(Some(event)) => acts.extend(state.machine.step(self.now(), event)),
                Err(err) if state.reads => end_process(&err.to_string()),
                Err(err) => state.ended = Some(err.to_string()),
            }
        }
        self.news.notify_all();
    }

    fn act(&self, state: &mut State, act: SpaceAct) -> io::Result<Option<SpaceEvent>> {
        match act {
            SpaceAct::Open(open) => self.write(state, &head(&open)?),
            SpaceAct::Send { at, record } => self.send(state, at, record)?,
            SpaceAct::Disk {
                n,
                step: DiskStep::Receive { from, files },
            } => state.wanted = Some(Wanted { n, from, files }),
            SpaceAct::Disk {
                n,
                step: step @ DiskStep::Level { .. },
            } => state.beside = Some((n, step)),
            SpaceAct::Disk { n, step } => {
                self.disk(step)?;
                return Ok(Some(SpaceEvent::Saved(n)));
            }
            SpaceAct::Read => {
                self.nothing_is_half_there()?;
                state.reads = true;
            }
            SpaceAct::Serve => {
                state.reads = true;
                self.serves.store(true, Ordering::Release);
            }
            SpaceAct::LetGo(at) => {
                state.bytes = state.bytes.split_off(&at);
                state.bytes.remove(&at);
                state.settled = Some(at);
            }
            SpaceAct::Refuse(refuses) => self.refuses.store(refuses, Ordering::Release),
            SpaceAct::Asleep => state.asleep = true,
            SpaceAct::End(Why::Rebase) => {
                end_with(BEGINS_ANEW, &format!("{}: Rebase", self.settings.space))
            }
            SpaceAct::End(why) => {
                return Err(io::Error::other(format!(
                    "{}: {why:?}",
                    self.settings.space
                )));
            }
        }
        Ok(None)
    }

    fn write(&self, state: &State, bytes: &[u8]) {
        if let Some(out) = &state.out
            && send(out, bytes).is_err()
        {
            // The listener notices and connects again.
            let _ = out.shutdown(Shutdown::Both);
        }
    }

    fn send(&self, state: &mut State, at: Position, record: Record) -> io::Result<()> {
        let (record, bytes) = match state.bytes.get(&at) {
            Some((kept, bytes, _)) => (kept.clone().unwrap_or(record), Arc::clone(bytes)),
            None => {
                let (record, bytes) = self.what_lies_here(at, record)?;
                let bytes = Arc::new(bytes);
                let kept = (Some(record.clone()), Arc::clone(&bytes), boot_ms());
                state.bytes.insert(at, kept);
                (record, bytes)
            }
        };
        if let Some(out) = &state.out
            && send_record(out, &self.settings.space, (at, &record), None, &bytes).is_err()
        {
            let _ = out.shutdown(Shutdown::Both);
        }
        Ok(())
    }

    fn now(&self) -> Moment {
        Moment::from_ms(self.began.elapsed().as_millis() as u64)
    }

    fn note(&self, change: impl FnOnce(&mut Runs)) -> io::Result<()> {
        let mut runs = self.runs.lock().unwrap_or_else(PoisonError::into_inner);
        let mut new = runs.clone();
        change(&mut new);
        new.save(&self.root)?;
        *runs = new;
        Ok(())
    }

    /// The first commit of a new database is confirmed, and its writer does not know it yet.
    pub fn note_new(&self, file: &DbFile) -> io::Result<()> {
        room::once_there_is_room(|| {
            self.note(|runs| {
                runs.files.insert(file.clone());
                runs.gone.remove(file);
            })
        })
    }

    /// The next start trusts none of the files here.
    pub fn sync_failed(&self) {
        self.disk.has_failed();
    }

    /// Gives the change its number and sends it. Without a connection it is sent with the next one.
    pub fn hand_over(&self, event: SpaceEvent, bytes: Vec<u8>) -> Position {
        let mut state = self.lock();
        self.step_with(&mut state, event, bytes);
        state
            .machine
            .last_waiting()
            .unwrap_or_else(|| end_process("a change got no number"))
    }

    /// There is no time after which this gives up: a commit reported as failed could still arrive.
    pub fn wait(&self, at: Position) {
        let mut state = self.lock();
        while state.settled < Some(at) {
            state = self
                .news
                .wait(state)
                .unwrap_or_else(PoisonError::into_inner);
        }
    }

    /// [`Space::wait`], or less for a Space without a second place while its host may confirm alone.
    pub fn wait_for_commit(&self, at: Position) {
        let mut state = self.lock();
        while state.settled < Some(at) && !state.may_answer_alone() {
            // Time alone changes nothing for the better, so only news end this.
            let woken = self.news.wait(state);
            state = woken.unwrap_or_else(PoisonError::into_inner);
        }
    }

    /// Before a byte of a database or its log is changed.
    pub fn wait_to_write(&self) {
        if self.serves.load(Ordering::Acquire) {
            return;
        }
        let began = Instant::now();
        let waits = |_: &mut State| !self.serves.load(Ordering::Acquire);
        let woken = self.news.wait_while(self.lock(), waits);
        drop(woken.unwrap_or_else(PoisonError::into_inner));
        trace::took(began, || {
            "a write that waited for the note of the start".into()
        });
    }

    /// SQLite gives back its write lock and shows this to others. Ends the process if it is not what was handed over.
    pub fn unlocked(&self, file: DbFile, shown: Mark) {
        self.step(&mut self.lock(), SpaceEvent::Unlocked { file, shown });
    }

    /// Sends the notes that lie beside the databases, and says whether everything is safe in time.
    /// Nothing may be written any more after this.
    pub fn fall_asleep(&self, limit: Duration) -> bool {
        self.wait_to_write();
        let there = |note: &Note| self.root.join(note.name()).exists();
        let notes = Note::ALL.into_iter().filter(there).collect();
        let mut state = self.lock();
        self.step(&mut state, SpaceEvent::Sleep { notes });
        let waits = |state: &mut State| !state.asleep;
        let woken = self.news.wait_timeout_while(state, limit, waits);
        let (state, _) = woken.unwrap_or_else(PoisonError::into_inner);
        state.asleep
    }

    pub fn last_made(&self) -> Option<Position> {
        self.lock().machine.last_made()
    }

    /// No second place for a while: a server refuses what would change something before it begins.
    pub fn refuses(&self) -> bool {
        self.refuses.load(Ordering::Acquire) && !self.lock().may_answer_alone()
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}
