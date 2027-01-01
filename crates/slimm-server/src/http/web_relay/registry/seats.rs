// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What becomes of a seat that is taken: resumed, sent through, dropped or given up.

use std::sync::Arc;

use serde_json::Value;

use super::{Conn, Inner, Relay, RoomKey, Seated, deliver, new_resume, relieve, welcome_to};
use crate::auth::hash_secret;
use crate::http::web_relay::frames;

impl Relay {
    /// Takes a dropped seat back with a fresh token, closing a connection that still holds it.
    pub(in crate::http::web_relay) fn resume(
        &self,
        token: &str,
        conn: Conn,
    ) -> Result<Seated, &'static str> {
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
    pub(in crate::http::web_relay) fn send(
        &self,
        at: &Seated,
        serial: u64,
        to: &str,
        data: &Value,
    ) -> bool {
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
    pub(in crate::http::web_relay) fn detach(self: &Arc<Self>, at: &Seated, serial: u64) {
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
        crate::blocking::detached(async move {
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
    pub(in crate::http::web_relay) fn leave(&self, at: &Seated, serial: u64, reason: &'static str) {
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
}
