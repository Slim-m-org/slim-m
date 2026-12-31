// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the gateway remembers, so that a bot that was away can ask for what it missed.

use std::collections::HashMap;
use std::sync::Mutex;
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

use serde_json::Value;
use tokio::sync::Notify;

pub type Said = (&'static str, Value);

/// One sign-in. Its events are the log from `from` on, as far as `intents` ask for them.
#[derive(Clone)]
pub struct Session {
    pub intents: u64,
    /// The two frames that greeted it: numbers one and two.
    pub greeting: Vec<Said>,
    from: usize,
}

#[derive(Default)]
struct State {
    log: Vec<Said>,
    sessions: HashMap<String, Session>,
    made: u64,
    /// Rises when every open line has to drop.
    cuts: u64,
    /// Rises when whoever is on a line has to sign in anew on the same one.
    turns: u64,
}

/// Everything that ever happened, in order.
#[derive(Default)]
pub struct Log {
    state: Mutex<State>,
    pub more: Notify,
    lines: AtomicUsize,
}

/// One connection that is open.
pub struct OpenLine<'a>(&'a Log);

impl Drop for OpenLine<'_> {
    fn drop(&mut self) {
        self.0.lines.fetch_sub(1, Relaxed);
    }
}

/// Events a session's intents ask for; commands always come.
fn wanted(name: &str, intents: u64) -> bool {
    let bit = match name {
        "INTERACTION_CREATE" => return true,
        name if name.starts_with("MESSAGE_REACTION") => 10,
        name if name.starts_with("MESSAGE_POLL") => 24,
        name if name.starts_with("MESSAGE_") => 9,
        name if name.starts_with("GUILD_MEMBER") => 1,
        name if name.starts_with("GUILD_BAN") => 2,
        "GUILD_EMOJIS_UPDATE" => 3,
        "WEBHOOKS_UPDATE" => 5,
        _ => 0,
    };
    intents & (1 << bit) != 0
}

impl Log {
    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().expect("no panic holds this")
    }

    pub fn send(&self, said: Said) {
        self.state().log.push(said);
        self.more.notify_waiters();
    }

    pub fn open(&self, intents: u64, greet: impl FnOnce(&str) -> Vec<Said>) -> String {
        let mut state = self.state();
        state.made += 1;
        let id = format!("made-up-{}", state.made);
        let session = Session {
            intents,
            greeting: greet(&id),
            from: state.log.len(),
        };
        state.sessions.insert(id.clone(), session);
        id
    }

    pub fn is_open(&self, session: &str) -> bool {
        self.state().sessions.contains_key(session)
    }

    /// The frames of a session after number `seq`, each with its own number.
    pub fn after(&self, session: &str, seq: u64) -> Vec<(u64, Said)> {
        let state = self.state();
        let Some(session) = state.sessions.get(session) else {
            return Vec::new();
        };
        let log = state.log[session.from..].iter();
        let own = log.filter(|(name, _)| wanted(name, session.intents));
        let all = session.greeting.iter().chain(own);
        let numbered = all.enumerate().map(|(at, said)| (at as u64 + 1, said));
        numbered
            .skip(usize::try_from(seq).unwrap_or(usize::MAX))
            .map(|(seq, said)| (seq, said.clone()))
            .collect()
    }

    pub fn line(&self) -> OpenLine<'_> {
        self.lines.fetch_add(1, Relaxed);
        OpenLine(self)
    }

    pub fn lines(&self) -> usize {
        self.lines.load(Relaxed)
    }

    pub fn cuts(&self) -> u64 {
        self.state().cuts
    }

    /// Drops every open line; `forget` also makes resuming impossible.
    pub fn cut(&self, forget: bool) {
        let mut state = self.state();
        state.cuts += 1;
        if forget {
            state.sessions.clear();
        }
        drop(state);
        self.more.notify_waiters();
    }

    pub fn turns(&self) -> u64 {
        self.state().turns
    }

    /// Ends every session on the line it is open on.
    pub fn turn_out(&self) {
        let mut state = self.state();
        state.turns += 1;
        state.sessions.clear();
        drop(state);
        self.more.notify_waiters();
    }

    /// How many frames were ever sent under a name.
    pub fn count(&self, name: &str) -> usize {
        self.state().log.iter().filter(|(n, _)| *n == name).count()
    }
}
