// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The relay behind a module's web app over real sockets (decision 0149): who hears what, who
//! hosts, and every way a seat is lost or taken back.

use std::time::Duration;

use serde_json::{Value, json};
use slimm_server::http::web_relay::Timing;

use crate::support::web_app_world::{Arena, arena, ended, install_app, next, quiet, send, vanish};

fn names(peers: &Value) -> Vec<String> {
    peers
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["name"].as_str().unwrap().to_owned())
        .collect()
}

#[tokio::test]
async fn a_first_peer_hosts_and_a_second_is_announced() {
    let a = arena("slimm-wa-welcome", 12).await;
    let (nia, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut first, welcome) = a.join(&nia).await;
    assert_eq!(welcome["v"], 1);
    assert_eq!(welcome["you"], welcome["host"]);
    assert_eq!(welcome["max_players"], 12);
    assert_eq!(names(&welcome["peers"]), ["ann"]);
    assert!(welcome["room"].as_str().unwrap().len() >= 8);
    assert!(!welcome["resume"].as_str().unwrap().is_empty());
    assert_ne!(
        welcome["you"],
        json!(nia.user.to_string()),
        "a peer id is never the user id"
    );

    let (_second, joined) = a.join(&bo).await;
    assert_eq!(joined["host"], welcome["you"]);
    assert_eq!(names(&joined["peers"]), ["ann", "bo"]);
    assert_eq!(joined["room"], welcome["room"]);

    let announce = next(&mut first).await;
    assert_eq!(announce["t"], "join");
    assert_eq!(announce["peer"]["id"], joined["you"]);
    assert_eq!(announce["peer"]["name"], "bo");
}

#[tokio::test]
async fn a_member_keeps_one_id_across_visits_and_never_shares_it_between_modules() {
    let a = arena("slimm-wa-member", 12).await;
    install_app(&a.w, "second", 12, None).await;
    let (nia, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut first, welcome) = a.join(&nia).await;
    let id = welcome["peers"][0]["member"].clone();
    assert_eq!(id.as_str().unwrap().len(), 64);
    assert_ne!(id, json!(nia.user.to_string()), "never the user id");

    let (bo_socket, joined) = a.join(&bo).await;
    let announce = next(&mut first).await;
    assert_eq!(announce["peer"]["member"], joined["peers"][1]["member"]);
    assert_eq!(joined["peers"][0]["member"], id);
    assert_ne!(joined["peers"][1]["member"], id);
    drop(bo_socket);

    let (_again, back) = a.join(&nia).await;
    let mine = back["peers"]
        .as_array()
        .unwrap()
        .iter()
        .find(|p| p["id"] == back["you"])
        .unwrap();
    assert_ne!(back["you"], welcome["you"], "a new visit is a new peer");
    assert_eq!(mine["member"], id);

    let (_other, second) = a.join_module(&nia, "second").await;
    assert_ne!(second["peers"][0]["member"], id);
}

#[tokio::test]
async fn a_message_reaches_the_peers_it_names_and_nobody_else() {
    let a = arena("slimm-wa-send", 12).await;
    let people = [
        a.member("ann").await,
        a.member("bo").await,
        a.member("cy").await,
    ];
    let (mut host, hw) = a.join(&people[0]).await;
    let (mut bo, bw) = a.join(&people[1]).await;
    let (mut cy, cw) = a.join(&people[2]).await;
    next(&mut host).await;
    next(&mut host).await;
    next(&mut bo).await;

    send(&mut bo, json!({"t": "send", "to": "all", "d": {"x": 1}})).await;
    for peer in [&mut host, &mut cy] {
        let heard = next(peer).await;
        assert_eq!(heard, json!({"t": "msg", "from": bw["you"], "d": {"x": 1}}));
    }
    quiet(&mut bo).await;

    send(
        &mut cy,
        json!({"t": "send", "to": "host", "d": "to the host"}),
    )
    .await;
    assert_eq!(next(&mut host).await["d"], "to the host");
    quiet(&mut bo).await;

    send(&mut host, json!({"t": "send", "to": "host", "d": 7})).await;
    let echoed = next(&mut host).await;
    assert_eq!(
        (echoed["from"].clone(), echoed["d"].clone()),
        (hw["you"].clone(), json!(7))
    );

    send(
        &mut host,
        json!({"t": "send", "to": cw["you"], "d": [1, 2]}),
    )
    .await;
    assert_eq!(next(&mut cy).await["d"], json!([1, 2]));
    quiet(&mut bo).await;

    send(&mut host, json!({"t": "ping", "n": 41.5})).await;
    assert_eq!(next(&mut host).await, json!({"t": "pong", "n": 41.5}));
}

#[tokio::test]
async fn leaving_tells_the_room_and_hands_the_host_to_the_longest_present() {
    let a = arena("slimm-wa-handover", 12).await;
    let people = [
        a.member("ann").await,
        a.member("bo").await,
        a.member("cy").await,
    ];
    let (host, _) = a.join(&people[0]).await;
    let (mut bo, bw) = a.join(&people[1]).await;
    let (mut cy, cw) = a.join(&people[2]).await;
    next(&mut bo).await;

    let mut host = host;
    host.close(None).await.unwrap();
    for peer in [&mut bo, &mut cy] {
        assert_eq!(next(peer).await["t"], "leave");
        let named = next(peer).await;
        assert_eq!(named, json!({"t": "host", "id": bw["you"]}));
    }

    bo.close(None).await.unwrap();
    assert_eq!(next(&mut cy).await["t"], "leave");
    assert_eq!(next(&mut cy).await, json!({"t": "host", "id": cw["you"]}));
}

#[tokio::test]
async fn a_dropped_peer_keeps_its_seat_for_the_resume_window() {
    let a = arena("slimm-wa-resume", 12).await;
    let people = [
        a.member("ann").await,
        a.member("bo").await,
        a.member("cy").await,
    ];
    let (mut host, hw) = a.join(&people[0]).await;
    let (mut bo, bw) = a.join(&people[1]).await;
    let (cy, cw) = a.join(&people[2]).await;
    next(&mut host).await;
    next(&mut host).await;
    next(&mut bo).await;

    vanish(cy);
    quiet(&mut host).await;
    quiet(&mut bo).await;
    let mut back = a
        .open_with(json!({"t": "hello", "v": 1, "resume": cw["resume"]}))
        .await;
    let welcome = next(&mut back).await;
    assert_eq!(welcome["you"], cw["you"], "the same peer id comes back");
    assert_ne!(welcome["resume"], cw["resume"], "the token is spent");
    assert_eq!(welcome["host"], hw["you"]);
    assert_eq!(names(&welcome["peers"]), ["ann", "bo", "cy"]);
    quiet(&mut host).await;

    send(&mut back, json!({"t": "send", "to": "all", "d": "again"})).await;
    let heard = next(&mut bo).await;
    assert_eq!(
        (heard["from"].clone(), heard["d"].clone()),
        (cw["you"].clone(), json!("again"))
    );
    assert_eq!(bw["host"], hw["you"]);
}

#[tokio::test]
async fn a_seat_not_taken_back_in_time_is_lost() {
    let a = arena("slimm-wa-expire", 12).await;
    a.w.state.dock.web_relay().set_timing(Timing {
        resume_window: Duration::from_millis(300),
        ..Timing::default()
    });
    let (nia, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut host, _) = a.join(&nia).await;
    let (gone, gw) = a.join(&bo).await;
    next(&mut host).await;

    vanish(gone);
    let left = next(&mut host).await;
    assert_eq!(left, json!({"t": "leave", "id": gw["you"]}));
    let mut late = a
        .open_with(json!({"t": "hello", "v": 1, "resume": gw["resume"]}))
        .await;
    assert_eq!(ended(&mut late).await.as_deref(), Some("bad_ticket"));
}

#[tokio::test]
async fn a_newer_connection_replaces_the_older_one() {
    let a = arena("slimm-wa-replaced", 12).await;
    let (nia, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut watcher, _) = a.join(&bo).await;
    let (mut old, ow) = a.join(&nia).await;
    next(&mut watcher).await;

    let (_new, nw) = a.join(&nia).await;
    assert_eq!(ended(&mut old).await.as_deref(), Some("replaced"));
    assert_eq!(
        next(&mut watcher).await,
        json!({"t": "leave", "id": ow["you"]})
    );
    let joined = next(&mut watcher).await;
    assert_eq!(joined["peer"]["id"], nw["you"]);
    assert_ne!(nw["you"], ow["you"]);
}

#[tokio::test]
async fn a_full_room_turns_the_next_one_away() {
    let a = arena("slimm-wa-full", 2).await;
    let people = [
        a.member("ann").await,
        a.member("bo").await,
        a.member("cy").await,
    ];
    let (_one, _) = a.join(&people[0]).await;
    let (_two, _) = a.join(&people[1]).await;
    let ticket = a.ticket(&people[2], "arena").await;
    let mut third = a
        .open_with(json!({"t": "hello", "v": 1, "ticket": ticket}))
        .await;
    assert_eq!(ended(&mut third).await.as_deref(), Some("room_full"));
}

#[tokio::test]
async fn sending_too_fast_closes_only_that_connection() {
    let a = arena("slimm-wa-fast", 12).await;
    let (nia, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut calm, _) = a.join(&nia).await;
    let (mut noisy, nw) = a.join(&bo).await;
    next(&mut calm).await;

    for _ in 0..400 {
        send(&mut noisy, json!({"t": "send", "to": "all", "d": 1})).await;
    }
    assert_eq!(ended(&mut noisy).await.as_deref(), Some("too_fast"));
    let mut heard = 0;
    loop {
        let frame = next(&mut calm).await;
        if frame["t"] == "leave" {
            assert_eq!(frame["id"], nw["you"]);
            break;
        }
        heard += 1;
    }
    assert!((100..=140).contains(&heard), "the burst was {heard}");
}

#[tokio::test]
async fn an_oversized_frame_ends_the_connection_and_frees_the_seat() {
    let a = arena("slimm-wa-big", 12).await;
    let (nia, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut calm, _) = a.join(&nia).await;
    let (mut big, bw) = a.join(&bo).await;
    next(&mut calm).await;

    let filler = "x".repeat(5000);
    send(&mut big, json!({"t": "send", "to": "all", "d": filler})).await;
    assert_eq!(ended(&mut big).await, None);
    assert_eq!(
        next(&mut calm).await,
        json!({"t": "leave", "id": bw["you"]})
    );
    quiet(&mut calm).await;
}

#[tokio::test]
async fn a_bad_ticket_is_turned_away_and_a_ticket_works_once() {
    let a = arena("slimm-wa-ticket", 12).await;
    let nia = a.member("ann").await;
    let mut wrong = a
        .open_with(json!({"t": "hello", "v": 1, "ticket": "nope"}))
        .await;
    assert_eq!(ended(&mut wrong).await.as_deref(), Some("bad_ticket"));
    let mut old = a
        .open_with(json!({"t": "hello", "v": 2, "ticket": "x"}))
        .await;
    assert_eq!(ended(&mut old).await.as_deref(), Some("bad_ticket"));
    let mut rude = a.open_with(json!({"t": "send", "to": "all", "d": 1})).await;
    assert_eq!(ended(&mut rude).await.as_deref(), Some("bad_ticket"));

    let ticket = a.ticket(&nia, "arena").await;
    let hello = json!({"t": "hello", "v": 1, "ticket": ticket});
    let mut once = a.open_with(hello.clone()).await;
    assert_eq!(next(&mut once).await["t"], "welcome");
    let mut twice = a.open_with(hello).await;
    assert_eq!(ended(&mut twice).await.as_deref(), Some("bad_ticket"));
}

#[tokio::test]
async fn an_expired_ticket_is_refused() {
    let a = arena("slimm-wa-expired", 12).await;
    a.w.state.dock.web_relay().set_timing(Timing {
        ticket_ttl: Duration::from_millis(100),
        ..Timing::default()
    });
    let nia = a.member("ann").await;
    let ticket = a.ticket(&nia, "arena").await;
    tokio::time::sleep(Duration::from_millis(250)).await;
    let mut late = a
        .open_with(json!({"t": "hello", "v": 1, "ticket": ticket}))
        .await;
    assert_eq!(ended(&mut late).await.as_deref(), Some("bad_ticket"));
}

#[tokio::test]
async fn a_ticket_belongs_to_the_module_it_was_made_for() {
    let a = arena("slimm-wa-module", 12).await;
    install_app(&a.w, "second", 12, None).await;
    let (nia, bo) = (a.member("ann").await, a.member("bo").await);
    let (_one, first) = a.join(&nia).await;
    let (_two, other) = a.join_module(&nia, "second").await;
    assert_ne!(
        first["room"], other["room"],
        "two modules never share a room"
    );

    let (_three, again) = a.join_module(&bo, "second").await;
    assert_eq!(again["room"], other["room"]);
    assert_eq!(names(&again["peers"]), ["ann", "bo"]);

    let ticket = a.ticket(&bo, "arena").await;
    a.w.store.set_module_enabled("arena", false).await.unwrap();
    let mut off = a
        .open_with(json!({"t": "hello", "v": 1, "ticket": ticket}))
        .await;
    assert_eq!(ended(&mut off).await.as_deref(), Some("module_off"));
}

#[tokio::test]
async fn losing_the_session_or_the_module_mid_game_closes_the_connection() {
    let a = arena("slimm-wa-access", 12).await;
    a.w.state.dock.web_relay().set_timing(Timing {
        recheck_every: Duration::from_millis(150),
        ..Timing::default()
    });
    let people = [
        a.member("ann").await,
        a.member("bo").await,
        a.member("cy").await,
    ];
    let (mut keeps, _) = a.join(&people[0]).await;
    let (mut signed_out, so) = a.join(&people[1]).await;
    next(&mut keeps).await;
    let sessions = a.w.store.live_session_ids(people[1].user).await.unwrap();
    for session in sessions {
        a.w.store.revoke_session(session).await.unwrap();
    }
    assert_eq!(ended(&mut signed_out).await.as_deref(), Some("removed"));
    assert_eq!(
        next(&mut keeps).await,
        json!({"t": "leave", "id": so["you"]})
    );

    a.w.store.set_module_enabled("arena", false).await.unwrap();
    assert_eq!(ended(&mut keeps).await.as_deref(), Some("module_off"));
    assert_eq!(a.w.state.dock.web_relay().rooms_open(), 0);
}

#[tokio::test]
async fn a_member_timed_out_mid_game_loses_the_seat() {
    let a = arena("slimm-wa-timeout", 12).await;
    a.w.state.dock.web_relay().set_timing(Timing {
        recheck_every: Duration::from_millis(150),
        ..Timing::default()
    });
    let (nia, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut keeps, _) = a.join(&nia).await;
    let (mut timed_out, _) = a.join(&bo).await;
    next(&mut keeps).await;
    let until = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
        + 3_600_000;
    a.w.store
        .set_member_timeout(bo.user, until, None, nia.user)
        .await
        .unwrap();
    assert_eq!(ended(&mut timed_out).await.as_deref(), Some("removed"));
}

#[tokio::test]
async fn a_silent_connection_is_dropped_and_its_seat_expires() {
    let a = arena("slimm-wa-silent", 12).await;
    a.w.state.dock.web_relay().set_timing(Timing {
        ping_every: Duration::from_millis(100),
        silent_after: Duration::from_millis(400),
        resume_window: Duration::from_millis(200),
        ..Timing::default()
    });
    let (nia, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut live, _) = a.join(&nia).await;
    let (deaf, dw) = a.join(&bo).await;
    next(&mut live).await;

    let left = tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let frame = next(&mut live).await;
            if frame["t"] == "leave" {
                return frame;
            }
        }
    })
    .await
    .expect("the silent peer was never dropped");
    assert_eq!(left["id"], dw["you"]);
    drop(deaf);
}

#[tokio::test]
async fn the_deployment_caps_how_many_rooms_a_module_holds() {
    let a: Arena = arena("slimm-wa-rooms", 12).await;
    let mut held = Vec::new();
    for n in 0..65 {
        let member = a.member(&format!("p{n}")).await;
        let channel =
            a.w.store
                .create_channel(&format!("room-{n}"), "text")
                .await
                .unwrap()
                .id;
        let request = axum::http::Request::builder()
            .method("POST")
            .uri(format!("/channels/{channel}/web-apps/arena/sessions"))
            .header("authorization", format!("Bearer {}", member.token))
            .body(axum::body::Body::empty())
            .unwrap();
        let response = tower::ServiceExt::oneshot(a.w.router.clone(), request)
            .await
            .unwrap();
        let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .unwrap();
        let ticket = serde_json::from_slice::<Value>(&bytes).unwrap()["ticket"]
            .as_str()
            .unwrap()
            .to_owned();
        let mut ws = a
            .open_with(json!({"t": "hello", "v": 1, "ticket": ticket}))
            .await;
        if n < 64 {
            assert_eq!(next(&mut ws).await["t"], "welcome", "room {n}");
            held.push(ws);
        } else {
            assert_eq!(ended(&mut ws).await.as_deref(), Some("room_full"));
        }
    }
}
