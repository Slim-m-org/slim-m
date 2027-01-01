// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who agreed to what. An offer is a one-time code a Space shows; an agreement
//! is one server's owner answering it for that one Space.

use std::collections::{HashMap, HashSet};
use std::sync::Mutex;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use sha2::{Digest, Sha256};
use tokio::sync::{oneshot, watch};
use uuid::Uuid;

use crate::error::End;

/// What a Space offers: the code it shows and the address it is reached at.
#[derive(Debug, Clone)]
pub struct Offer {
    pub code: String,
    pub space: String,
    /// Whether whoever runs the Space's server set that address, not just the request that asked.
    pub is_settled: bool,
    pub valid_for: Duration,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Agreement {
    pub guild: u64,
    pub owner: u64,
    pub space: String,
    pub agreed_at_ms: i64,
    /// What the server was called when its owner agreed.
    pub name: String,
}

type Tag = [u8; 32];

/// What the question under a code is about.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Question {
    pub space: String,
    pub is_settled: bool,
    /// Not only read, but written to as well, for as long as it lasts.
    pub is_link: bool,
}

struct Open {
    is_link: bool,
    space: String,
    is_settled: bool,
    until: Instant,
    answer: oneshot::Sender<Agreement>,
}

/// A code that was typed and still waits for its button.
struct Asked {
    code: Tag,
    guild: u64,
    user: u64,
}

type Running = (u64, watch::Sender<Option<End>>);

#[derive(Default)]
struct State {
    offers: HashMap<Tag, Open>,
    asked: HashMap<Uuid, Asked>,
    /// Running moves of a server, each with the owner who agreed.
    running: HashMap<u64, Vec<Running>>,
    /// Servers whose owner agreed just now, until a move takes that up.
    fresh: HashSet<u64>,
    /// Why a server's agreements ended, which holds for one that is taken up later as well,
    /// until the owner agrees again.
    ended: HashMap<u64, End>,
}

#[derive(Default)]
pub struct Consents(Mutex<State>);

fn tag(code: &str) -> Tag {
    let plain: String = code.chars().filter(char::is_ascii_alphanumeric).collect();
    Sha256::digest(plain.to_ascii_uppercase()).into()
}

impl State {
    fn drop_old(&mut self) {
        let now = Instant::now();
        self.offers
            .retain(|_, offer| offer.until > now && !offer.answer.is_closed());
        let offers = &self.offers;
        self.asked
            .retain(|_, asked| offers.contains_key(&asked.code));
    }
}

impl Consents {
    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        self.0.lock().expect("nothing panics under this lock")
    }

    pub fn offer(&self, offer: Offer) -> oneshot::Receiver<Agreement> {
        self.open(offer, false)
    }

    pub fn offer_link(&self, offer: Offer) -> oneshot::Receiver<Agreement> {
        self.open(offer, true)
    }

    fn open(&self, offer: Offer, is_link: bool) -> oneshot::Receiver<Agreement> {
        let (answer, answered) = oneshot::channel();
        let open = Open {
            is_link,
            space: offer.space,
            is_settled: offer.is_settled,
            until: Instant::now() + offer.valid_for,
            answer,
        };
        self.state().offers.insert(tag(&offer.code), open);
        answered
    }

    /// No code that was shown for a copy before is answered any more.
    pub fn withdraw(&self) {
        self.state().offers.retain(|_, offer| offer.is_link);
    }

    /// The owner typed a code: what it is for, and what the button has to send back.
    pub fn ask(&self, code: &str, guild: u64, user: u64) -> Option<(Question, Uuid)> {
        let mut state = self.state();
        state.drop_old();
        let code = tag(code);
        let open = state.offers.get(&code)?;
        let question = Question {
            space: open.space.clone(),
            is_settled: open.is_settled,
            is_link: open.is_link,
        };
        let button = Uuid::now_v7();
        state.asked.insert(button, Asked { code, guild, user });
        Some((question, button))
    }

    /// The owner pressed the button. A code answers once.
    pub fn agree(&self, button: Uuid, (guild, name): (u64, &str), user: u64) -> Option<Agreement> {
        let mut state = self.state();
        state.drop_old();
        let asked = state.asked.get(&button)?;
        if (asked.guild, asked.user) != (guild, user) {
            return None;
        }
        let code = state.asked.remove(&button)?.code;
        let open = state.offers.remove(&code)?;
        let since = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default();
        let agreement = Agreement {
            guild,
            owner: user,
            space: open.space,
            agreed_at_ms: since.as_millis() as i64,
            name: name.to_owned(),
        };
        open.answer.send(agreement.clone()).ok()?;
        state.ended.remove(&guild);
        state.fresh.insert(guild);
        Some(agreement)
    }

    pub fn decline(&self, button: Uuid) {
        self.state().asked.remove(&button);
    }

    /// Follows an agreement for as long as the returned receiver lives. One that ended already
    /// is over from the start.
    pub fn hold(&self, agreement: &Agreement) -> watch::Receiver<Option<End>> {
        let mut state = self.state();
        state.fresh.remove(&agreement.guild);
        let (end, ended) = watch::channel(state.ended.get(&agreement.guild).copied());
        let running = state.running.entry(agreement.guild).or_default();
        running.retain(|(_, end)| !end.is_closed());
        running.push((agreement.owner, end));
        ended
    }

    /// Ends every move of a server, also one that is not taken up yet, and says whether there
    /// was one.
    pub fn end(&self, guild: u64, why: End) -> bool {
        let mut state = self.state();
        state.ended.insert(guild, why);
        let mut any = state.fresh.remove(&guild);
        let running = state.running.remove(&guild).unwrap_or_default();
        for (_, end) in running {
            any |= end.send(Some(why)).is_ok();
        }
        any
    }

    /// Discord named the server's owner; a move that somebody else agreed to is over.
    pub fn owner_is(&self, guild: u64, owner: u64) {
        let mut state = self.state();
        if let Some(running) = state.running.get_mut(&guild) {
            running.retain(|(agreed, end)| {
                if *agreed != owner {
                    let _ = end.send(Some(End::OwnerChanged));
                }
                *agreed == owner
            });
        }
    }
}
