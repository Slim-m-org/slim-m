// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The live rooms, in memory only (decision 0149): who holds a seat, who hosts, and the bounded
//! queue each connection reads its frames from. Nothing here awaits, so no lock is held across one.

use std::collections::{HashMap, VecDeque};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, RwLock};

use rand_core::{OsRng, RngCore};
use serde_json::Value;
use tokio::sync::{mpsc, oneshot};

use self::host::{elect, relieve};
use super::frames::{self, PeerName, Welcome};
use super::pending::Pending;
use super::tickets::{Grant, Tickets};
use super::timing::Timing;
use crate::auth::{generate_secret, hash_secret};
use crate::ids::{ChannelId, SessionId, UserId};

/// Rooms one module may hold at once.
pub(super) const MAX_ROOMS_PER_MODULE: usize = 64;
/// Seats one member may hold across every room and module at once.
pub(super) const MAX_SEATS_PER_MEMBER: usize = 4;
/// Connections the whole deployment may hold open.
pub(super) const MAX_CONNECTIONS: usize = 256;
/// Frames waiting for one connection before it is closed for being too slow.
pub(super) const QUEUE_FRAMES: usize = 256;

#[derive(Clone, PartialEq, Eq, Hash, Debug)]
pub(super) struct RoomKey {
    pub(super) module_id: String,
    pub(super) channel_id: ChannelId,
}

/// A connection's end of the room: its queue, and the way to tell it to close.
pub(super) struct Conn {
    /// Whether the page may use the shared half of its store, for the `welcome` to say.
    pub(super) shared_data: bool,
    pub(super) serial: u64,
    tx: mpsc::Sender<Arc<str>>,
    kick: Option<oneshot::Sender<&'static str>>,
}

/// What a connection task holds: the queue to read, the kick to hear, and its own number.
pub(super) struct Handle {
    pub(super) serial: u64,
    pub(super) frames: mpsc::Receiver<Arc<str>>,
    pub(super) kicked: oneshot::Receiver<&'static str>,
}

/// Whom a seat belongs to, as the other pages see them.
pub(super) struct Who {
    pub(super) name: String,
    /// The module's own stable id for this member, so a page knows someone who comes back.
    pub(super) member: String,
}

struct Seat {
    id: String,
    user: UserId,
    session: SessionId,
    who: Who,
    conn: Option<Conn>,
    last_serial: u64,
    resume_hash: String,
    yielded: bool,
}

struct Room {
    id: String,
    max_players: u32,
    seats: Vec<Seat>,
    host: Option<String>,
    started_at_ms: i64,
}

#[derive(Default)]
struct Inner {
    rooms: HashMap<RoomKey, Room>,
    resumes: HashMap<String, (RoomKey, String)>,
    /// When each room last lost its final seat, for [`Relay::idle_since`].
    vacated: HashMap<RoomKey, i64>,
    /// When the session that ended at `vacated` began.
    last_started: HashMap<RoomKey, i64>,
}

/// Where a connection sits: its room and its peer id.
pub(super) struct Seated {
    pub(super) key: RoomKey,
    pub(super) peer: String,
}

/// Who an old seat belongs to, read before it is taken back.
pub(super) struct SeatOwner {
    pub(super) grant: Grant,
}

/// Tells how many connections are open and gives one back when dropped.
pub(super) struct Permit(Arc<AtomicUsize>);

impl Drop for Permit {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

pub struct Relay {
    inner: Mutex<Inner>,
    pub(super) tickets: Tickets,
    timing: RwLock<Timing>,
    open: Arc<AtomicUsize>,
    pub(super) pending: Pending,
    next_serial: AtomicU64,
    started_at_ms: i64,
}

impl Default for Relay {
    fn default() -> Self {
        Self {
            inner: Mutex::default(),
            tickets: Tickets::default(),
            timing: RwLock::new(Timing::default()),
            open: Arc::default(),
            pending: Pending::default(),
            next_serial: AtomicU64::new(1),
            started_at_ms: crate::store::now_ms(),
        }
    }
}

fn random_id() -> String {
    let mut bytes = [0u8; 8];
    OsRng.fill_bytes(&mut bytes);
    crate::media::to_hex(&bytes)
}

fn peers(room: &Room) -> Vec<PeerName<'_>> {
    room.seats
        .iter()
        .map(|s| PeerName {
            id: &s.id,
            name: &s.who.name,
            member: &s.who.member,
        })
        .collect()
}

/// Queues `frame` for every connected seat `wanted` accepts; the seats whose queue was full.
fn deliver(room: &Room, frame: &Arc<str>, wanted: impl Fn(&Seat) -> bool) -> Vec<String> {
    let mut slow = Vec::new();
    for seat in &room.seats {
        let Some(conn) = &seat.conn else { continue };
        if wanted(seat) && conn.tx.try_send(Arc::clone(frame)).is_err() && !conn.tx.is_closed() {
            slow.push(seat.id.clone());
        }
    }
    slow
}

impl Inner {
    fn vacate(&mut self, key: &RoomKey, started_at_ms: i64) {
        self.vacated.insert(key.clone(), crate::store::now_ms());
        self.last_started.insert(key.clone(), started_at_ms);
    }

    /// Takes `peer` out of its room at once, closing its connection with `reason` and telling the others.
    fn remove(&mut self, key: &RoomKey, peer: &str, reason: &'static str) {
        let mut work = VecDeque::from([(peer.to_owned(), reason)]);
        while let Some((peer, reason)) = work.pop_front() {
            let Some(room) = self.rooms.get_mut(key) else {
                return;
            };
            let Some(at) = room.seats.iter().position(|s| s.id == peer) else {
                continue;
            };
            let mut seat = room.seats.remove(at);
            self.resumes.remove(&seat.resume_hash);
            if let Some(kick) = seat.conn.as_mut().and_then(|c| c.kick.take()) {
                let _ = kick.send(reason);
            }
            if room.seats.is_empty() {
                let started = room.started_at_ms;
                self.rooms.remove(key);
                self.vacate(key, started);
                return;
            }
            let mut slow = deliver(room, &frames::leave(&seat.id), |_| true);
            if room.host.as_deref() == Some(seat.id.as_str()) {
                slow.extend(elect(room));
            }
            work.extend(slow.into_iter().map(|id| (id, "too_slow")));
        }
    }

    /// Closes every room `which` picks, each connection with `reason`.
    fn end_where(&mut self, which: impl Fn(&RoomKey) -> bool, reason: &'static str) {
        let keys: Vec<RoomKey> = self.rooms.keys().filter(|k| which(k)).cloned().collect();
        for key in keys {
            let Some(room) = self.rooms.remove(&key) else {
                continue;
            };
            self.vacate(&key, room.started_at_ms);
            for mut seat in room.seats {
                self.resumes.remove(&seat.resume_hash);
                if let Some(kick) = seat.conn.as_mut().and_then(|c| c.kick.take()) {
                    let _ = kick.send(reason);
                }
            }
        }
    }
}

impl Relay {
    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub fn timing(&self) -> Timing {
        *self.timing.read().unwrap_or_else(PoisonError::into_inner)
    }

    /// Replaces the clocks; for tests that cannot wait half a minute.
    pub fn set_timing(&self, timing: Timing) {
        *self.timing.write().unwrap_or_else(PoisonError::into_inner) = timing;
    }

    /// A slot for one more connection, or `None` at the deployment's cap.
    pub(super) fn try_connect(&self) -> Option<Permit> {
        let taken = self.open.fetch_add(1, Ordering::AcqRel);
        if taken >= MAX_CONNECTIONS {
            self.open.fetch_sub(1, Ordering::AcqRel);
            return None;
        }
        Some(Permit(Arc::clone(&self.open)))
    }

    pub(super) fn new_conn(&self) -> (Conn, Handle) {
        let serial = self.next_serial.fetch_add(1, Ordering::Relaxed);
        let (tx, frames) = mpsc::channel(QUEUE_FRAMES);
        let (kick, kicked) = oneshot::channel();
        let conn = Conn {
            shared_data: false,
            serial,
            tx,
            kick: Some(kick),
        };
        (
            conn,
            Handle {
                serial,
                frames,
                kicked,
            },
        )
    }

    /// Seats `grant`'s member in the room it names, replacing a seat they already hold there.
    pub(super) fn join(
        &self,
        grant: &Grant,
        who: Who,
        max_players: u32,
        conn: Conn,
    ) -> Result<Seated, &'static str> {
        let key = RoomKey {
            module_id: grant.module_id.clone(),
            channel_id: grant.channel,
        };
        let mut inner = self.lock();
        let held = inner.rooms.get(&key).and_then(|r| {
            r.seats
                .iter()
                .find(|s| s.user == grant.user)
                .map(|s| s.id.clone())
        });
        if let Some(old) = held {
            inner.remove(&key, &old, "replaced");
        }
        let seats_held: usize = inner
            .rooms
            .values()
            .map(|r| r.seats.iter().filter(|s| s.user == grant.user).count())
            .sum();
        if seats_held >= MAX_SEATS_PER_MEMBER {
            return Err("room_full");
        }
        if !inner.rooms.contains_key(&key) {
            let rooms = inner
                .rooms
                .keys()
                .filter(|k| k.module_id == key.module_id)
                .count();
            if rooms >= MAX_ROOMS_PER_MODULE {
                return Err("room_full");
            }
            inner.rooms.insert(
                key.clone(),
                Room {
                    id: random_id(),
                    max_players,
                    seats: Vec::new(),
                    host: None,
                    started_at_ms: crate::store::now_ms(),
                },
            );
        }
        let Inner { rooms, resumes, .. } = &mut *inner;
        let room = rooms.get_mut(&key).ok_or("room_full")?;
        if room.seats.len() >= usize::try_from(room.max_players).unwrap_or(usize::MAX) {
            return Err("room_full");
        }
        let (resume, resume_hash) = new_resume();
        let peer = random_id();
        if room.host.is_none() {
            room.host = Some(peer.clone());
        }
        let announce = frames::join(&PeerName {
            id: &peer,
            name: &who.name,
            member: &who.member,
        });
        room.seats.push(Seat {
            id: peer.clone(),
            user: grant.user,
            session: grant.session,
            who,
            last_serial: conn.serial,
            conn: Some(conn),
            resume_hash: resume_hash.clone(),
            yielded: false,
        });
        resumes.insert(resume_hash, (key.clone(), peer.clone()));
        let moved = relieve(room);
        welcome_to(room, &peer, &resume);
        let mut slow = deliver(room, &announce, |s| s.id != peer);
        if let Some(moved) = moved {
            slow.extend(deliver(room, &moved, |s| s.id != peer));
        }
        for id in slow {
            inner.remove(&key, &id, "too_slow");
        }
        Ok(Seated { key, peer })
    }

    /// Who the seat a resume token names belongs to, without touching it.
    pub(super) fn owner_of(&self, token: &str) -> Option<SeatOwner> {
        let inner = self.lock();
        let (key, peer) = inner.resumes.get(&hash_secret(token))?;
        let seat = inner.rooms.get(key)?.seats.iter().find(|s| &s.id == peer)?;
        Some(SeatOwner {
            grant: Grant {
                user: seat.user,
                session: seat.session,
                channel: key.channel_id,
                module_id: key.module_id.clone(),
            },
        })
    }

    /// Takes a dropped seat back with a fresh token, closing a connection that still holds it.
    pub(super) fn resume(&self, token: &str, conn: Conn) -> Result<Seated, &'static str> {
        let mut inner = self.lock();
        let Inner { rooms, resumes, .. } = &mut *inner;
        let (key, peer) = resumes.remove(&hash_secret(token)).ok_or("bad_ticket")?;
        let room = rooms.get_mut(&key).ok_or("bad_ticket")?;
        let at = room
            .seats
            .iter()
            .position(|s| s.id == peer)
            .ok_or("bad_ticket")?;
        let (resume, resume_hash) = new_resume();
        let seat = &mut room.seats[at];
        if let Some(kick) = seat.conn.as_mut().and_then(|c| c.kick.take()) {
            let _ = kick.send("replaced");
        }
        seat.last_serial = conn.serial;
        seat.yielded = false;
        seat.conn = Some(conn);
        seat.resume_hash.clone_from(&resume_hash);
        resumes.insert(resume_hash, (key.clone(), peer.clone()));
        let mut slow = Vec::new();
        if room.host.is_none() {
            room.host = Some(peer.clone());
            slow = deliver(room, &frames::host(&peer), |s| s.id != peer);
        } else if let Some(moved) = relieve(room) {
            slow = deliver(room, &moved, |s| s.id != peer);
        }
        welcome_to(room, &peer, &resume);
        for id in slow {
            inner.remove(&key, &id, "too_slow");
        }
        Ok(Seated { key, peer })
    }

    /// Passes `data` on from `peer` to `to`; false when that connection no longer holds its seat.
    pub(super) fn send(&self, at: &Seated, serial: u64, to: &str, data: &Value) -> bool {
        let mut inner = self.lock();
        let Some(room) = inner.rooms.get(&at.key) else {
            return false;
        };
        let holds = room
            .seats
            .iter()
            .any(|s| s.id == at.peer && s.conn.as_ref().is_some_and(|c| c.serial == serial));
        if !holds {
            return false;
        }
        let frame = frames::msg(&at.peer, data);
        let slow = match to {
            "all" => deliver(room, &frame, |s| s.id != at.peer),
            "host" => {
                let host = room.host.clone().unwrap_or_default();
                deliver(room, &frame, |s| s.id == host)
            }
            other => deliver(room, &frame, |s| s.id == other),
        };
        for id in slow {
            inner.remove(&at.key, &id, "too_slow");
        }
        true
    }

    /// The connection ended without saying goodbye: keep its seat for the resume window.
    pub(super) fn detach(self: &Arc<Self>, at: &Seated, serial: u64) {
        let window = self.timing().resume_window;
        let moves;
        {
            let mut inner = self.lock();
            let Some(room) = inner.rooms.get_mut(&at.key) else {
                return;
            };
            let Some(seat) = room.seats.iter_mut().find(|s| s.id == at.peer) else {
                return;
            };
            if seat.conn.as_ref().is_none_or(|c| c.serial != serial) {
                return;
            }
            seat.conn = None;
            let was_host = room.host.as_deref() == Some(at.peer.as_str());
            let others_live = room.seats.iter().any(|s| s.conn.is_some());
            if was_host && !others_live {
                room.host = None;
            }
            moves = was_host && others_live;
        }
        if moves {
            self.schedule_host_move(at.key.clone(), at.peer.clone(), serial);
        }
        let relay = Arc::clone(self);
        let (key, peer) = (at.key.clone(), at.peer.clone());
        tokio::spawn(async move {
            tokio::time::sleep(window).await;
            relay.expire(&key, &peer, serial);
        });
    }

    fn expire(&self, key: &RoomKey, peer: &str, serial: u64) {
        let mut inner = self.lock();
        let gone = inner
            .rooms
            .get(key)
            .and_then(|r| r.seats.iter().find(|s| s.id == peer))
            .is_some_and(|s| s.conn.is_none() && s.last_serial == serial);
        if gone {
            inner.remove(key, peer, "going_away");
        }
    }

    /// The connection that holds this seat is leaving for good.
    pub(super) fn leave(&self, at: &Seated, serial: u64, reason: &'static str) {
        let mut inner = self.lock();
        let holds = inner
            .rooms
            .get(&at.key)
            .and_then(|r| r.seats.iter().find(|s| s.id == at.peer))
            .is_some_and(|s| s.conn.as_ref().is_some_and(|c| c.serial == serial));
        if holds {
            inner.remove(&at.key, &at.peer, reason);
        }
    }

    /// Closes every room of `module_id`: it was turned off, replaced or removed.
    pub(crate) fn end_module(&self, module_id: &str) {
        self.lock()
            .end_where(|k| k.module_id == module_id, "module_off");
    }

    /// Since when nobody has held a seat in `module_id`'s room in `channel`, or `None` while someone does.
    /// A seat in its resume window still counts, and a room never seen since the server started counts from the start.
    pub(crate) fn idle_since(&self, channel: ChannelId, module_id: &str) -> Option<i64> {
        let inner = self.lock();
        let key = RoomKey {
            module_id: module_id.to_owned(),
            channel_id: channel,
        };
        if inner.rooms.get(&key).is_some_and(|r| !r.seats.is_empty()) {
            return None;
        }
        Some(
            inner
                .vacated
                .get(&key)
                .copied()
                .unwrap_or(self.started_at_ms),
        )
    }

    /// Tickets, for the routes that hand them out.
    pub(crate) fn mint_ticket(&self, grant: Grant, now_ms: i64) -> Option<(String, i64)> {
        let ttl = self.timing().ticket_ttl;
        crate::sleep::work::keep_for("web_apps", ttl);
        self.tickets.mint(grant, ttl, now_ms)
    }

    /// How many rooms are open.
    pub fn rooms_open(&self) -> usize {
        self.lock().rooms.len()
    }
}

fn new_resume() -> (String, String) {
    let token = generate_secret();
    let hash = hash_secret(&token);
    (token, hash)
}

fn welcome_to(room: &Room, peer: &str, resume: &str) {
    let Some(seat) = room.seats.iter().find(|s| s.id == peer) else {
        return;
    };
    let Some(conn) = &seat.conn else {
        return;
    };
    let frame = frames::welcome(&Welcome {
        you: peer,
        host: room.host.as_deref().unwrap_or(peer),
        room: &room.id,
        max_players: room.max_players,
        peers: peers(room),
        resume,
        shared_data: conn.shared_data,
    });
    let _ = conn.tx.try_send(frame);
}

mod host;
mod view;

#[cfg(test)]
mod tests;
