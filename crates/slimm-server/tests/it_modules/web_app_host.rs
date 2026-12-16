// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Who hosts a room (decision 0149): yielding the role, and a dropped host's role moving after a grace.

use std::time::Duration;

use serde_json::json;
use slimm_server::http::web_relay::Timing;

use crate::support::web_app_world::{Arena, arena, next, quiet, send, vanish};

fn grace(a: &Arena, host_grace: Duration) {
    a.w.state.dock.web_relay().set_timing(Timing {
        host_grace,
        ..Timing::default()
    });
}

#[tokio::test]
async fn a_host_that_yields_hands_the_role_to_the_next_and_everyone_hears_it() {
    let a = arena("slimm-wa-yield", 12).await;
    let people = [
        a.member("ann").await,
        a.member("bo").await,
        a.member("cy").await,
    ];
    let (mut ann, aw) = a.join(&people[0]).await;
    let (mut bo, bw) = a.join(&people[1]).await;
    let (mut cy, _) = a.join(&people[2]).await;
    next(&mut ann).await;
    next(&mut ann).await;
    next(&mut bo).await;

    send(&mut bo, json!({"t": "yield"})).await;
    quiet(&mut ann).await;

    send(&mut ann, json!({"t": "yield"})).await;
    for peer in [&mut ann, &mut bo, &mut cy] {
        assert_eq!(next(peer).await, json!({"t": "host", "id": bw["you"]}));
    }

    send(&mut bo, json!({"t": "yield"})).await;
    for peer in [&mut ann, &mut bo, &mut cy] {
        let heard = next(peer).await;
        assert_ne!(heard["id"], bw["you"]);
        assert_ne!(
            heard["id"], aw["you"],
            "the peer that yielded is passed over"
        );
    }
}

#[tokio::test]
async fn a_yield_that_cannot_move_the_role_changes_nothing() {
    let a = arena("slimm-wa-yield-lone", 12).await;
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut lone, _) = a.join(&ann).await;
    send(&mut lone, json!({"t": "yield"})).await;
    quiet(&mut lone).await;

    let (mut other, ow) = a.join(&bo).await;
    next(&mut lone).await;
    send(&mut lone, json!({"t": "yield"})).await;
    assert_eq!(next(&mut other).await["id"], ow["you"]);
    assert_eq!(next(&mut lone).await["id"], ow["you"]);
    send(&mut other, json!({"t": "yield"})).await;
    quiet(&mut lone).await;
    quiet(&mut other).await;
    send(&mut lone, json!({"t": "yield", "off": true})).await;
    quiet(&mut other).await;
    send(&mut other, json!({"t": "yield"})).await;
    assert_eq!(next(&mut lone).await["t"], "host");
    assert_eq!(next(&mut other).await["t"], "host");
}

#[tokio::test]
async fn a_malformed_yield_is_ignored() {
    let a = arena("slimm-wa-yield-bad", 12).await;
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let (mut host, _) = a.join(&ann).await;
    let (mut other, _) = a.join(&bo).await;
    next(&mut host).await;
    send(&mut host, json!({"t": "yield", "off": "yes"})).await;
    quiet(&mut other).await;
    send(&mut host, json!({"t": "yield", "off": 3})).await;
    quiet(&mut other).await;
}

#[tokio::test]
async fn a_dropped_host_keeps_the_role_through_the_grace_then_loses_it() {
    let a = arena("slimm-wa-grace", 12).await;
    grace(&a, Duration::from_millis(700));
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let (host, hw) = a.join(&ann).await;
    let (mut second, sw) = a.join(&bo).await;

    vanish(host);
    quiet(&mut second).await;
    assert_eq!(
        next(&mut second).await,
        json!({"t": "host", "id": sw["you"]})
    );

    let mut back = a
        .open_with(json!({"t": "hello", "v": 1, "resume": hw["resume"]}))
        .await;
    let welcome = next(&mut back).await;
    assert_eq!(welcome["you"], hw["you"]);
    assert_eq!(welcome["host"], sw["you"], "it comes back as a normal peer");
    quiet(&mut second).await;
}

#[tokio::test]
async fn a_host_back_inside_the_grace_stays_host_and_nobody_is_told_otherwise() {
    let a = arena("slimm-wa-grace-back", 12).await;
    grace(&a, Duration::from_millis(600));
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let (host, hw) = a.join(&ann).await;
    let (mut second, _) = a.join(&bo).await;

    vanish(host);
    let mut back = a
        .open_with(json!({"t": "hello", "v": 1, "resume": hw["resume"]}))
        .await;
    let welcome = next(&mut back).await;
    assert_eq!(welcome["host"], hw["you"]);
    tokio::time::sleep(Duration::from_millis(900)).await;
    quiet(&mut second).await;
    quiet(&mut back).await;
}

#[tokio::test]
async fn a_lone_host_who_drops_is_still_host_when_it_resumes() {
    let a = arena("slimm-wa-grace-lone", 12).await;
    grace(&a, Duration::from_millis(100));
    let ann = a.member("ann").await;
    let (host, hw) = a.join(&ann).await;
    vanish(host);
    tokio::time::sleep(Duration::from_millis(400)).await;
    let mut back = a
        .open_with(json!({"t": "hello", "v": 1, "resume": hw["resume"]}))
        .await;
    assert_eq!(next(&mut back).await["host"], hw["you"]);
}

#[tokio::test]
async fn a_yield_racing_a_drop_leaves_one_host_all_agree_on() {
    let a = arena("slimm-wa-race", 12).await;
    grace(&a, Duration::from_millis(200));
    let people = [
        a.member("ann").await,
        a.member("bo").await,
        a.member("cy").await,
    ];
    let (mut host, hw) = a.join(&people[0]).await;
    let (mut bo, bw) = a.join(&people[1]).await;
    let (mut cy, _) = a.join(&people[2]).await;
    next(&mut host).await;
    next(&mut host).await;
    next(&mut bo).await;

    send(&mut host, json!({"t": "yield"})).await;
    send(&mut host, json!({"t": "yield"})).await;
    vanish(host);
    for peer in [&mut bo, &mut cy] {
        assert_eq!(next(peer).await, json!({"t": "host", "id": bw["you"]}));
    }
    tokio::time::sleep(Duration::from_millis(600)).await;
    quiet(&mut bo).await;
    quiet(&mut cy).await;

    let mut back = a
        .open_with(json!({"t": "hello", "v": 1, "resume": hw["resume"]}))
        .await;
    assert_eq!(next(&mut back).await["host"], bw["you"]);
}
