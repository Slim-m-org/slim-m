// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use serde_json::Value;

fn grant(module: &str, channel: ChannelId) -> Grant {
    Grant {
        user: UserId::generate(),
        session: SessionId::generate(),
        channel,
        module_id: module.to_owned(),
    }
}

pub(super) fn who(name: &str) -> Who {
    Who {
        name: name.to_owned(),
        member: String::new(),
    }
}

fn seat(relay: &Relay, grant: &Grant) -> (Seated, Handle) {
    let (conn, handle) = relay.new_conn();
    (relay.join(grant, who("p"), 8, conn).unwrap(), handle)
}

#[test]
fn the_deployment_holds_at_most_256_connections() {
    let relay = Relay::default();
    let permits: Vec<_> = (0..MAX_CONNECTIONS)
        .map(|_| relay.try_connect().unwrap())
        .collect();
    assert!(relay.try_connect().is_none());
    drop(permits);
    assert!(relay.try_connect().is_some());
}

#[test]
fn a_module_holds_at_most_64_rooms() {
    let relay = Relay::default();
    let mut held = Vec::new();
    for _ in 0..MAX_ROOMS_PER_MODULE {
        held.push(seat(&relay, &grant("arena", ChannelId::generate())));
    }
    let (conn, _handle) = relay.new_conn();
    let refused = relay.join(&grant("arena", ChannelId::generate()), who("p"), 8, conn);
    assert_eq!(refused.err(), Some("room_full"));
    let (conn, _handle) = relay.new_conn();
    assert!(
        relay
            .join(&grant("other", ChannelId::generate()), who("p"), 8, conn)
            .is_ok(),
        "another module has its own rooms"
    );
}

#[test]
fn one_member_holds_at_most_a_few_seats_across_rooms() {
    let relay = Relay::default();
    let (user, session) = (UserId::generate(), SessionId::generate());
    let mine = |module: &str| Grant {
        user,
        session,
        channel: ChannelId::generate(),
        module_id: module.to_owned(),
    };
    let mut held = Vec::new();
    for _ in 0..MAX_SEATS_PER_MEMBER {
        held.push(seat(&relay, &mine("arena")));
    }
    let (conn, _handle) = relay.new_conn();
    let refused = relay.join(&mine("other"), who("p"), 8, conn);
    assert_eq!(refused.err(), Some("room_full"));
    let (conn, _handle) = relay.new_conn();
    assert!(
        relay
            .join(&grant("arena", ChannelId::generate()), who("q"), 8, conn)
            .is_ok(),
        "another member still gets a room"
    );
}

#[test]
fn rejoining_a_room_does_not_count_twice() {
    let relay = Relay::default();
    let g = grant("arena", ChannelId::generate());
    for _ in 0..(MAX_SEATS_PER_MEMBER * 2) {
        seat(&relay, &g);
    }
}

#[test]
fn a_peer_that_cannot_keep_up_is_closed_and_the_rest_carry_on() {
    let relay = Relay::default();
    let channel = ChannelId::generate();
    let (talker, mut talker_handle) = seat(&relay, &grant("arena", channel));
    let (_slow, mut slow_handle) = seat(&relay, &grant("arena", channel));
    let serial = talker_handle.serial;
    for n in 0..(QUEUE_FRAMES + 8) {
        assert!(relay.send(&talker, serial, "all", &Value::from(n)));
    }
    assert_eq!(slow_handle.kicked.try_recv(), Ok("too_slow"));
    while talker_handle.frames.try_recv().is_ok() {}
    assert_eq!(relay.rooms_open(), 1, "the talker still holds the room");
}

#[test]
fn an_empty_room_is_forgotten() {
    let relay = Relay::default();
    let (at, handle) = seat(&relay, &grant("arena", ChannelId::generate()));
    assert_eq!(relay.rooms_open(), 1);
    relay.leave(&at, handle.serial, "going_away");
    assert_eq!(relay.rooms_open(), 0);
}

#[test]
fn a_connection_that_is_not_current_cannot_touch_the_seat() {
    let relay = Relay::default();
    let (at, handle) = seat(&relay, &grant("arena", ChannelId::generate()));
    assert!(!relay.send(&at, handle.serial + 1000, "all", &Value::Null));
    relay.leave(&at, handle.serial + 1000, "going_away");
    assert_eq!(relay.rooms_open(), 1);
}
