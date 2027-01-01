// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who hosts a room: the election, a host handing the role on, and the grace before a dropped
//! host's role moves. Every change happens under the relay's one lock, so everyone is told in order.

use std::sync::Arc;

use super::{Inner, Relay, Room, RoomKey, Seated, deliver, frames};

/// The longest-present live peer, passing over those that yielded while any other is live.
pub(super) fn successor(room: &Room) -> Option<String> {
    let live = || room.seats.iter().filter(|s| s.conn.is_some());
    live()
        .find(|s| !s.yielded)
        .or_else(|| live().next())
        .map(|s| s.id.clone())
}

/// Names the successor host, telling everyone; the seats whose queue was full.
pub(super) fn elect(room: &mut Room) -> Vec<String> {
    room.host = successor(room);
    match &room.host {
        Some(id) => deliver(room, &frames::host(id), |_| true),
        None => Vec::new(),
    }
}

/// Moves the role off a live host that yielded, once a live peer that has not is there to take it.
/// The `host` frame is the caller's to deliver, so a newcomer's `welcome` and `join` can go first.
pub(super) fn relieve(room: &mut Room) -> Option<Arc<str>> {
    let host = room
        .seats
        .iter()
        .find(|s| Some(&s.id) == room.host.as_ref())?;
    if host.conn.is_none() || !host.yielded {
        return None;
    }
    let next = room
        .seats
        .iter()
        .find(|s| s.conn.is_some() && !s.yielded)?
        .id
        .clone();
    let frame = frames::host(&next);
    room.host = Some(next);
    Some(frame)
}

impl Inner {
    fn drop_slow(&mut self, key: &RoomKey, slow: Vec<String>) {
        for id in slow {
            self.remove(key, &id, "too_slow");
        }
    }
}

impl Relay {
    /// A peer steps back from hosting, or with `off` is eligible again, and the role moves if its holder has stepped back; false when this connection no longer holds its seat.
    pub(in crate::http::web_relay) fn yield_role(
        &self,
        at: &Seated,
        serial: u64,
        off: bool,
    ) -> bool {
        let mut inner = self.lock();
        let Some(room) = inner.rooms.get_mut(&at.key) else {
            return false;
        };
        let holds = room
            .seats
            .iter()
            .any(|s| s.id == at.peer && s.conn.as_ref().is_some_and(|c| c.serial == serial));
        if !holds {
            return false;
        }
        if let Some(me) = room.seats.iter_mut().find(|s| s.id == at.peer) {
            me.yielded = !off;
        }
        if let Some(moved) = relieve(room) {
            let slow = deliver(room, &moved, |_| true);
            inner.drop_slow(&at.key, slow);
        }
        true
    }

    /// Moves a dropped host's role after the grace, unless it came back or the role already moved.
    pub(super) fn move_host(&self, key: &RoomKey, peer: &str, serial: u64) {
        let mut inner = self.lock();
        let Some(room) = inner.rooms.get_mut(key) else {
            return;
        };
        let still_gone = room
            .seats
            .iter()
            .any(|s| s.id == peer && s.conn.is_none() && s.last_serial == serial);
        if !still_gone || room.host.as_deref() != Some(peer) {
            return;
        }
        let slow = elect(room);
        inner.drop_slow(key, slow);
    }

    /// Starts the grace for a dropped host's role.
    pub(super) fn schedule_host_move(self: &Arc<Self>, key: RoomKey, peer: String, serial: u64) {
        let grace = self.timing().host_grace;
        let relay = Arc::clone(self);
        crate::blocking::detached(async move {
            tokio::time::sleep(grace).await;
            relay.move_host(&key, &peer, serial);
        });
    }
}

#[cfg(test)]
mod tests {
    use std::time::Duration;

    use serde_json::Value;

    use super::super::tests::who;
    use super::super::*;
    use crate::http::web_relay::timing::Timing;

    const GRACE: Duration = Duration::from_millis(60);

    fn relay() -> Arc<Relay> {
        let relay = Arc::new(Relay::default());
        relay.set_timing(Timing {
            host_grace: GRACE,
            ..Timing::default()
        });
        relay
    }

    /// The next frame of type `t` in a queue, passing over the others.
    fn frame_of(handle: &mut Handle, t: &str) -> Option<Value> {
        while let Ok(text) = handle.frames.try_recv() {
            let value: Value = serde_json::from_str(&text).unwrap();
            if value["t"] == t {
                return Some(value);
            }
        }
        None
    }

    /// Seats a new peer and reads its welcome: the seat, its connection and its resume token.
    fn join(relay: &Relay, channel: ChannelId) -> (Seated, Handle, String) {
        let grant = Grant {
            user: UserId::generate(),
            session: SessionId::generate(),
            channel,
            module_id: "arena".into(),
        };
        let (conn, mut handle) = relay.new_conn();
        let at = relay.join(&grant, who("p"), 8, conn).unwrap();
        let token = frame_of(&mut handle, "welcome").unwrap()["resume"]
            .as_str()
            .unwrap()
            .to_owned();
        (at, handle, token)
    }

    /// The `host` frames waiting in a queue, in order.
    fn hosts(handle: &mut Handle) -> Vec<String> {
        let mut out = Vec::new();
        while let Some(value) = frame_of(handle, "host") {
            out.push(value["id"].as_str().unwrap().to_owned());
        }
        out
    }

    #[test]
    fn the_role_goes_to_whoever_has_not_yielded() {
        let relay = relay();
        let channel = ChannelId::generate();
        let (a, mut ha, _) = join(&relay, channel);
        let (b, mut hb, _) = join(&relay, channel);
        let (c, mut hc, _) = join(&relay, channel);
        // b steps back before it ever hosts, so it is passed over when a does.
        relay.yield_role(&b, hb.serial, false);
        assert!(hosts(&mut hc).is_empty(), "a still hosts");
        relay.yield_role(&a, ha.serial, false);
        for h in [&mut ha, &mut hb, &mut hc] {
            assert_eq!(hosts(h), vec![c.peer.clone()]);
        }
        relay.yield_role(&c, hc.serial, false);
        assert!(
            hosts(&mut ha).is_empty(),
            "every live peer has yielded: the host stays"
        );
        relay.yield_role(&b, hb.serial, true);
        for h in [&mut ha, &mut hb, &mut hc] {
            assert_eq!(hosts(h), vec![b.peer.clone()], "b is back to take it");
        }
        relay.yield_role(&a, ha.serial, true);
        assert!(hosts(&mut hc).is_empty(), "off takes nothing from a host");
    }

    #[test]
    fn a_newcomer_relieves_a_lone_host_that_yielded() {
        let relay = relay();
        let channel = ChannelId::generate();
        let (a, mut ha, _) = join(&relay, channel);
        relay.yield_role(&a, ha.serial, false);
        assert!(hosts(&mut ha).is_empty(), "nobody else is there");
        let grant = Grant {
            user: UserId::generate(),
            session: SessionId::generate(),
            channel,
            module_id: "arena".into(),
        };
        let (conn, mut hb) = relay.new_conn();
        let b = relay.join(&grant, who("p"), 8, conn).unwrap();
        let first: Value = serde_json::from_str(&hb.frames.try_recv().unwrap()).unwrap();
        assert_eq!(first["t"], "welcome", "nothing comes before the welcome");
        assert_eq!(first["host"], b.peer.as_str());
        assert_eq!(hosts(&mut ha), vec![b.peer.clone()]);
        assert!(hosts(&mut hb).is_empty());
    }

    #[test]
    fn a_lone_host_cannot_yield_and_an_election_skips_the_yielded() {
        let relay = relay();
        let channel = ChannelId::generate();
        let (a, mut ha, _) = join(&relay, channel);
        relay.yield_role(&a, ha.serial, false);
        assert!(hosts(&mut ha).is_empty());
        let (b, hb, _) = join(&relay, channel);
        let (c, mut hc, _) = join(&relay, channel);
        assert_eq!(hosts(&mut ha), vec![b.peer.clone()]);
        relay.leave(&b, hb.serial, "going_away");
        assert_eq!(
            hosts(&mut hc),
            vec![c.peer.clone()],
            "the older yielded peer is passed over"
        );
    }

    #[tokio::test]
    async fn a_dropped_host_loses_the_role_after_the_grace_and_resumes_as_a_peer() {
        let relay = relay();
        let channel = ChannelId::generate();
        let (a, ha, token) = join(&relay, channel);
        let (b, mut hb, _) = join(&relay, channel);
        let (_c, mut hc, _) = join(&relay, channel);
        relay.detach(&a, ha.serial);
        assert!(hosts(&mut hb).is_empty(), "nothing moves inside the grace");
        tokio::time::sleep(GRACE * 4).await;
        assert_eq!(hosts(&mut hb), vec![b.peer.clone()]);
        assert_eq!(hosts(&mut hc), vec![b.peer.clone()]);

        let (conn, mut back) = relay.new_conn();
        relay.resume(&token, conn).unwrap();
        let welcome = frame_of(&mut back, "welcome").unwrap();
        assert_eq!(welcome["host"], b.peer.as_str());
        assert!(hosts(&mut hb).is_empty(), "nobody is told of a second host");
    }

    #[tokio::test]
    async fn a_host_back_in_time_stays_host_and_a_stale_timer_moves_nothing() {
        let relay = relay();
        let channel = ChannelId::generate();
        let (a, ha, token) = join(&relay, channel);
        let (_b, mut hb, _) = join(&relay, channel);
        relay.detach(&a, ha.serial);
        let (conn, mut back) = relay.new_conn();
        let serial = conn.serial;
        let resumed = relay.resume(&token, conn).unwrap();
        assert_eq!(
            frame_of(&mut back, "welcome").unwrap()["host"],
            a.peer.as_str()
        );
        tokio::time::sleep(GRACE * 4).await;
        assert!(
            hosts(&mut hb).is_empty(),
            "the first timer found the host back"
        );

        relay.detach(&resumed, serial);
        relay.detach(&resumed, serial);
        tokio::time::sleep(GRACE * 4).await;
        assert_eq!(hosts(&mut hb).len(), 1, "one move, however many timers");
    }

    #[tokio::test]
    async fn a_yield_racing_a_drop_leaves_one_host_everyone_names() {
        let relay = relay();
        let channel = ChannelId::generate();
        let (a, ha, _) = join(&relay, channel);
        let (b, mut hb, _) = join(&relay, channel);
        let (c, mut hc, _) = join(&relay, channel);
        relay.detach(&a, ha.serial);
        assert!(
            !relay.yield_role(&a, ha.serial, false),
            "a dropped connection cannot yield"
        );
        tokio::time::sleep(GRACE * 4).await;
        assert_eq!(hosts(&mut hb), vec![b.peer.clone()]);
        assert_eq!(hosts(&mut hc), vec![b.peer.clone()]);

        let (_d, mut hd, _) = join(&relay, channel);
        assert!(relay.yield_role(&b, hb.serial, false));
        relay.detach(&b, hb.serial);
        tokio::time::sleep(GRACE * 4).await;
        assert_eq!(hosts(&mut hc), vec![c.peer.clone()]);
        assert_eq!(hosts(&mut hd), vec![c.peer.clone()]);
    }

    #[tokio::test]
    async fn a_lone_host_that_drops_resumes_as_host() {
        let relay = relay();
        let (a, ha, token) = join(&relay, ChannelId::generate());
        relay.detach(&a, ha.serial);
        tokio::time::sleep(GRACE * 3).await;
        let (conn, mut back) = relay.new_conn();
        relay.resume(&token, conn).unwrap();
        assert_eq!(
            frame_of(&mut back, "welcome").unwrap()["host"],
            a.peer.as_str()
        );
    }
}
