// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What keeps this process from ending unnoticed: open connections, tasks that would lose
//! something, and things only its memory knows for a while.
//!
//! One for the process, like the process itself: a task deep in the store or the push sender has
//! no handle to pass one along. It costs a short lock per connection and task, and nothing reads
//! it unless a supervisor asks (see [`super`]).

use std::collections::BTreeMap;
use std::future::Future;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, LazyLock, Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use tokio::sync::Notify;
use tokio::task::JoinHandle;
use tokio::time::Instant;

/// How long nobody must have done anything here, unless whoever asks says otherwise. It only keeps
/// a visit from being cut into pieces: what memory holds longer has a name of its own here, or
/// goes through the sleep in a file ([`super::memory`]).
pub const QUIET: Duration = Duration::from_secs(5);

/// How long passes of the background sweeps may take to end once the server is asked to sleep.
const PASSES_END_WITHIN: Duration = Duration::from_secs(2);

static WORK: LazyLock<Work> = LazyLock::new(Work::new);

struct Work {
    state: Mutex<State>,
    /// Told when a pass, a task or a connection ends and when passes may begin again.
    changed: Notify,
}

struct State {
    connections: usize,
    /// Those of them whose other end the front door keeps while the server sleeps.
    parkable: usize,
    /// When somebody last did something here: a connection that closed, or a frame on a parkable one.
    quiet_since: Instant,
    /// Tasks that lose something when they are cut, by what they do.
    tasks: BTreeMap<&'static str, usize>,
    /// Until when memory holds something that is not written down, by what it is.
    kept: BTreeMap<&'static str, Instant>,
    passes: usize,
    /// While the server decides, no pass begins.
    is_closing: bool,
    /// This process is not for running a Space, so no pass begins at all.
    is_without_passes: bool,
    /// Sockets of before the sleep are still on their way back.
    is_expecting: bool,
    /// Nobody has been here since a sleep, so there is nothing in memory to wait out.
    is_untouched: bool,
}

impl Work {
    fn new() -> Self {
        Self {
            state: Mutex::new(State {
                connections: 0,
                parkable: 0,
                quiet_since: Instant::now(),
                tasks: BTreeMap::new(),
                kept: BTreeMap::new(),
                passes: 0,
                is_closing: false,
                is_without_passes: false,
                is_expecting: false,
                is_untouched: false,
            }),
            changed: Notify::new(),
        }
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// Starts the clock for the quiet time; called once as the server starts.
pub(crate) fn begin(has_slept: bool) {
    WORK.lock().is_untouched = has_slept;
}

impl State {
    fn use_now(&mut self) {
        self.quiet_since = Instant::now();
        self.is_untouched = false;
    }
}

/// Somebody did something on a connection that stays open.
pub(crate) fn used() {
    WORK.lock().use_now();
}

/// An open connection, for as long as this lives: with an upgrade it lives in the WebSocket.
#[derive(Debug)]
pub(crate) struct Connection(Link);

/// What a handler has of the connection it runs on.
#[derive(Debug, Clone)]
pub(crate) struct Link {
    is_parkable: Arc<AtomicBool>,
    /// Its end begins the quiet time anew. On a connection of the front door that takes a request
    /// of somebody this server knows; see [`super::visit`].
    counts_as_use: Arc<AtomicBool>,
}

pub(crate) fn connection() -> Connection {
    WORK.lock().connections += 1;
    Connection(Link {
        is_parkable: Arc::default(),
        counts_as_use: Arc::new(AtomicBool::new(true)),
    })
}

impl Connection {
    /// For one that the front door may have opened.
    pub(crate) fn link(&self) -> Link {
        self.0.counts_as_use.store(false, Ordering::Release);
        self.0.clone()
    }
}

impl Link {
    pub(crate) fn used_by_somebody(&self) {
        self.counts_as_use.store(true, Ordering::Release);
    }

    /// From now on the server may sleep with this connection open, and leaves it to the front door.
    pub(crate) fn park_on_sleep(&self) {
        let mut state = WORK.lock();
        if !self.is_parkable.swap(true, Ordering::AcqRel) {
            state.parkable += 1;
        }
    }
}

impl Drop for Connection {
    fn drop(&mut self) {
        let mut state = WORK.lock();
        state.connections -= 1;
        if self.0.is_parkable.load(Ordering::Acquire) {
            state.parkable -= 1;
        } else if self.0.counts_as_use.load(Ordering::Acquire) {
            state.use_now();
        }
        drop(state);
        WORK.changed.notify_waiters();
    }
}

/// A task that would lose something if the process ended now.
#[derive(Debug)]
pub(crate) struct Task(&'static str);

/// Counts one running task under `what`, a word a supervisor may show.
pub(crate) fn task(what: &'static str) -> Task {
    *WORK.lock().tasks.entry(what).or_default() += 1;
    Task(what)
}

impl Drop for Task {
    fn drop(&mut self) {
        let mut state = WORK.lock();
        if let Some(count) = state.tasks.get_mut(self.0) {
            *count -= 1;
            if *count == 0 {
                state.tasks.remove(self.0);
            }
        }
        drop(state);
        WORK.changed.notify_waiters();
    }
}

/// [`tokio::spawn`] for work that must be finished before the process ends by itself.
pub(crate) fn spawn<F>(what: &'static str, work: F) -> JoinHandle<F::Output>
where
    F: Future + Send + 'static,
    F::Output: Send + 'static,
{
    let running = task(what);
    crate::blocking::detached(async move {
        let _running = running;
        work.await
    })
}

/// Keeps the server awake for `how_long` from now, because something in memory lives that long.
pub(crate) fn keep_for(what: &'static str, how_long: Duration) {
    let until = Instant::now() + how_long;
    let mut state = WORK.lock();
    let kept = state.kept.entry(what).or_insert(until);
    *kept = until.max(*kept);
}

/// One pass of a background sweep: short, repeated, and none begins while the server decides.
#[derive(Debug)]
pub(crate) struct Pass(());

pub(crate) async fn pass() -> Pass {
    let begin = |state: &mut State| {
        let may_begin = !state.is_closing && !state.is_expecting && !state.is_without_passes;
        may_begin.then(|| {
            state.passes += 1;
            Pass(())
        })
    };
    until(begin).await
}

/// For a process that never runs the background sweeps.
pub(crate) fn never_pass() {
    WORK.lock().is_without_passes = true;
}

/// Looks again after every change until `look` finds something.
async fn until<T>(mut look: impl FnMut(&mut State) -> Option<T>) -> T {
    loop {
        let changed = WORK.changed.notified();
        tokio::pin!(changed);
        // Listening before the look, or a change in between is missed.
        changed.as_mut().enable();
        if let Some(found) = look(&mut WORK.lock()) {
            return found;
        }
        changed.await;
    }
}

/// Sockets of before the sleep are on their way back, and what a pass tells would miss them.
pub(crate) fn expect_sockets() {
    WORK.lock().is_expecting = true;
}

pub(crate) fn sockets_are_back() {
    WORK.lock().is_expecting = false;
    WORK.changed.notify_waiters();
}

/// Resolves once every socket of before the sleep is back or given up; at once without a sleep.
pub(crate) async fn sockets_back() {
    until(|state| (!state.is_expecting).then_some(())).await;
}

/// Resolves once no parkable connection and no counted task is left.
pub(crate) async fn settled() {
    until(|state| (state.parkable == 0 && state.tasks.is_empty()).then_some(())).await;
}

impl Drop for Pass {
    fn drop(&mut self) {
        WORK.lock().passes -= 1;
        WORK.changed.notify_waiters();
    }
}

/// On which terms a supervisor wants the server to sleep.
#[derive(Debug, Clone, Copy)]
pub(crate) struct Terms {
    /// Sockets the front door keeps do not hinder it.
    pub(crate) may_park: bool,
    /// How long nobody must have done anything here.
    pub(crate) quiet: Duration,
}

/// What the counts say at one moment.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Counts {
    pub(crate) connections: usize,
    pub(crate) parkable: usize,
    /// How long nobody has done anything here; `None` while a connection is open that counts.
    pub(crate) quiet_for: Option<Duration>,
    /// Everything here that keeps the server awake.
    pub(crate) because: Vec<&'static str>,
}

pub(crate) fn counts(terms: Terms) -> Counts {
    let now = Instant::now();
    let mut state = WORK.lock();
    state.kept.retain(|_, until| *until > now);
    let kept_by_door = if terms.may_park { state.parkable } else { 0 };
    let is_alone = state.connections == kept_by_door;
    let quiet_for = is_alone.then(|| now.duration_since(state.quiet_since));
    let mut because = Vec::new();
    match quiet_for {
        None => because.push("connections"),
        Some(quiet) if quiet < terms.quiet && !state.is_untouched => because.push("not_quiet_yet"),
        Some(_) => {}
    }
    if state.is_expecting {
        because.push("resuming");
    }
    because.extend(state.tasks.keys());
    because.extend(state.kept.keys());
    Counts {
        connections: state.connections,
        parkable: state.parkable,
        quiet_for,
        because,
    }
}

/// While this lives no pass begins. Dropped, everything goes on.
#[derive(Debug)]
pub(crate) struct Closing(());

/// Holds back the sweeps and waits for the pass that is running; `None` when it takes too long
/// or the server is closing already.
pub(crate) async fn close() -> Option<Closing> {
    let closing = {
        let mut state = WORK.lock();
        if state.is_closing || state.is_expecting {
            return None;
        }
        state.is_closing = true;
        Closing(())
    };
    let ended = until(|state| (state.passes == 0).then_some(()));
    let in_time = tokio::time::timeout(PASSES_END_WITHIN, ended).await;
    in_time.is_ok().then_some(closing)
}

impl Drop for Closing {
    fn drop(&mut self) {
        WORK.lock().is_closing = false;
        WORK.changed.notify_waiters();
    }
}

#[cfg(test)]
mod tests;
