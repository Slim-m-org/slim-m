// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The key-value store a web app's page reaches over its socket (decision 0149): a private half per
//! member, a shared half everyone can read and only the owner can write, and the limits on both.

use serde_json::{Value, json};
use slimm_server::store::{WebAppSlot, WebAppWrite};

use crate::support::web_app_package::admin;
use crate::support::web_app_world::{Arena, Member, arena, install_app, next, send};
use crate::support::ws::Client;

/// Sends one request and returns its answer, past whatever else the room says meanwhile.
async fn ask(ws: &mut Client, mut request: Value) -> Value {
    request["t"] = json!("store");
    request["id"] = json!(7);
    send(ws, request).await;
    loop {
        let frame = next(ws).await;
        if frame["t"] == "store" {
            assert_eq!(frame["id"], 7);
            return frame;
        }
    }
}

async fn set(ws: &mut Client, shared: bool, key: &str, d: Value) -> Value {
    ask(
        ws,
        json!({"op": "set", "shared": shared, "key": key, "d": d}),
    )
    .await
}

async fn get(ws: &mut Client, shared: bool, key: &str) -> Value {
    ask(ws, json!({"op": "get", "shared": shared, "key": key})).await["d"].clone()
}

async fn list(ws: &mut Client, mut request: Value) -> Value {
    request["op"] = json!("list");
    request["shared"] = json!(true);
    ask(ws, request).await
}

async fn open(a: &Arena, member: &Member) -> Client {
    a.join(member).await.0
}

fn slot<'a>(member: &Member, shared: bool, key: &'a str) -> WebAppSlot<'a> {
    WebAppSlot {
        module_id: "arena",
        user: member.user,
        shared,
        key,
    }
}

#[tokio::test]
async fn the_two_halves_are_apart_and_neither_reaches_another_member_or_module() {
    let a = arena("slimm-was-scope", 12).await;
    install_app(&a.w, "other", 12, None).await;
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let mut mine = open(&a, &ann).await;
    let mut theirs = open(&a, &bo).await;
    assert_eq!(
        set(&mut mine, false, "k", json!("private")).await["ok"],
        true
    );
    assert_eq!(set(&mut mine, true, "k", json!("shared")).await["ok"], true);
    assert_eq!(get(&mut mine, false, "k").await, "private");
    assert_eq!(get(&mut mine, true, "k").await, "shared");
    assert_eq!(get(&mut theirs, false, "k").await, Value::Null);
    assert_eq!(get(&mut theirs, true, "k").await, Value::Null);

    set(&mut theirs, true, "k", json!("bo's")).await;
    assert_eq!(get(&mut mine, true, "k").await, "shared");
    let (mut elsewhere, _) = a.join_module(&ann, "other").await;
    assert_eq!(get(&mut elsewhere, false, "k").await, Value::Null);
    assert_eq!(list(&mut elsewhere, json!({})).await["entries"], json!([]));
}

#[tokio::test]
async fn shared_entries_name_their_writer_even_when_that_member_is_away() {
    let a = arena("slimm-was-list", 12).await;
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let mut ws = open(&a, &ann).await;
    set(&mut ws, true, "score", json!(5)).await;
    set(&mut ws, true, "scoreboard", json!("not this one")).await;
    set(&mut ws, false, "score", json!("secret")).await;
    ws.close(None).await.unwrap();

    let mut ws = open(&a, &bo).await;
    set(&mut ws, true, "score", json!(9)).await;
    let found = list(&mut ws, json!({"key": "score"})).await;
    let entries = found["entries"].as_array().unwrap();
    assert_eq!(found["next"], Value::Null);
    let seen: Vec<_> = entries
        .iter()
        .map(|e| (e["name"].clone(), e["d"].clone(), e["mine"].clone()))
        .collect();
    assert_eq!(
        seen,
        [
            (json!("ann"), json!(5), json!(false)),
            (json!("bo"), json!(9), json!(true)),
        ]
    );
    assert!(!found.to_string().contains(&ann.user.to_string()));
    let all = list(&mut ws, json!({"prefix": "score"})).await;
    assert_eq!(all["entries"].as_array().unwrap().len(), 3);
}

#[tokio::test]
async fn a_long_list_comes_in_pages_without_gaps_or_repeats() {
    let a = arena("slimm-was-pages", 12).await;
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    for n in 0..60 {
        for who in [&ann, &bo] {
            let key = format!("level:{n:02}");
            let wrote =
                a.w.store
                    .write_web_app_value(slot(who, true, &key), Some("1"), None)
                    .await
                    .unwrap();
            assert!(matches!(wrote, WebAppWrite::Done(_)));
        }
    }
    let mut ws = open(&a, &ann).await;
    let (mut after, mut seen) = (Value::Null, Vec::new());
    loop {
        let page = list(&mut ws, json!({"prefix": "level:", "after": after})).await;
        for e in page["entries"].as_array().unwrap() {
            seen.push((e["key"].to_string(), e["name"].to_string()));
        }
        after = page["next"].clone();
        if after.is_null() {
            break;
        }
    }
    assert_eq!(seen.len(), 120);
    assert!(seen.is_sorted_by_key(|(key, _)| key.clone()));
    seen.sort();
    seen.dedup();
    assert_eq!(seen.len(), 120);
}

#[tokio::test]
async fn of_two_windows_on_one_version_only_the_first_write_lands() {
    let a = arena("slimm-was-cas", 12).await;
    let ann = a.member("ann").await;
    let mut ws = open(&a, &ann).await;
    let write = |d: i64, ver: i64| json!({"op": "set", "key": "n", "d": d, "ver": ver});
    let first = ask(&mut ws, write(1, 0)).await;
    let seen = first["ver"].as_i64().unwrap();
    assert_eq!(ask(&mut ws, write(2, seen)).await["ok"], true);
    let late = ask(&mut ws, write(3, seen)).await;
    assert_eq!(
        (&late["ok"], &late["error"]),
        (&json!(false), &json!("changed"))
    );
    assert_eq!(late["d"], 2);
    let now = late["ver"].as_i64().unwrap();
    assert_eq!(ask(&mut ws, write(3, now)).await["ok"], true);

    let gone = ask(&mut ws, json!({"op": "delete", "key": "n"})).await;
    assert_eq!((&gone["ok"], &gone["ver"]), (&json!(true), &json!(0)));
    assert_eq!(ask(&mut ws, write(4, 0)).await["ok"], true);
    assert_eq!(ask(&mut ws, write(5, seen)).await["error"], "changed");
}

#[tokio::test]
async fn each_limit_is_refused_by_name_and_keeps_what_was_there() {
    let a = arena("slimm-was-limits", 12).await;
    let ann = a.member("ann").await;
    let mut ws = open(&a, &ann).await;
    assert_eq!(
        set(&mut ws, false, "v", json!("x".repeat(2046))).await["ok"],
        true
    );
    let big = set(&mut ws, false, "v", json!("y".repeat(2047))).await;
    assert_eq!(big["error"], "too_big");
    assert_eq!(get(&mut ws, false, "v").await, json!("x".repeat(2046)));
    for key in ["", "a b", &"k".repeat(65)] {
        assert_eq!(set(&mut ws, false, key, json!(1)).await["error"], "bad_key");
    }
    let private_list = ask(&mut ws, json!({"op": "list"})).await;
    assert_eq!(private_list["error"], "bad_request");
    assert_eq!(
        list(&mut ws, json!({"after": "nope"})).await["error"],
        "bad_request"
    );

    let store = &a.w.store;
    for n in 1..64 {
        let key = format!("k{n}");
        let shared = n % 2 == 0;
        let wrote = store
            .write_web_app_value(slot(&ann, shared, &key), Some("1"), None)
            .await
            .unwrap();
        assert!(matches!(wrote, WebAppWrite::Done(_)), "{n}");
    }
    assert_eq!(
        set(&mut ws, true, "one-more", json!(1)).await["error"],
        "full"
    );
    assert_eq!(set(&mut ws, false, "v", json!(1)).await["ok"], true);
}

#[tokio::test]
async fn a_member_cannot_pass_the_byte_limit_with_few_keys() {
    let a = arena("slimm-was-bytes", 12).await;
    let ann = a.member("ann").await;
    let value = json!("x".repeat(2046)).to_string();
    let mut last = WebAppWrite::Gone;
    let mut held = 0;
    for n in 0..40 {
        let key = format!("k{n:02}");
        last =
            a.w.store
                .write_web_app_value(slot(&ann, false, &key), Some(&value), None)
                .await
                .unwrap();
        held += i32::from(matches!(last, WebAppWrite::Done(_)));
    }
    assert_eq!(last, WebAppWrite::Full);
    assert_eq!(held, 31);
}

#[tokio::test]
async fn the_shared_half_needs_the_manifest_to_have_asked() {
    let a = arena("slimm-was-approval", 12).await;
    install_app(&a.w, "private-app", 12, None).await;
    let ann = a.member("ann").await;
    let (mut ws, welcome) = a.join_module(&ann, "private-app").await;
    assert_eq!(welcome["store"]["shared"], false);
    assert_eq!(
        set(&mut ws, true, "k", json!(1)).await["error"],
        "not_shared"
    );
    assert_eq!(list(&mut ws, json!({})).await["error"], "not_shared");
    assert_eq!(set(&mut ws, false, "k", json!(1)).await["ok"], true);
    let (_, welcome) = a.join(&ann).await;
    assert_eq!(welcome["store"]["shared"], true);
    assert_eq!(welcome["store"]["max_value_bytes"], 2048);
}

#[tokio::test]
async fn asking_too_often_is_busy_and_the_game_goes_on() {
    let a = arena("slimm-was-rate", 12).await;
    let ann = a.member("ann").await;
    let mut ws = open(&a, &ann).await;
    let mut busy = 0;
    for _ in 0..80 {
        let answer = ask(&mut ws, json!({"op": "keys"})).await;
        busy += i32::from(answer["error"] == "busy");
    }
    assert!(busy >= 15, "only {busy} of 80 were refused");
    send(&mut ws, json!({"t": "ping", "n": 1})).await;
    assert_eq!(next(&mut ws).await["t"], "pong");
}

#[tokio::test]
async fn a_new_connection_does_not_bring_a_new_budget() {
    let a = arena("slimm-was-reconnect", 12).await;
    let ann = a.member("ann").await;
    let mut ws = open(&a, &ann).await;
    for _ in 0..60 {
        ask(&mut ws, json!({"op": "keys"})).await;
    }
    ws.close(None).await.unwrap();
    let mut ws = open(&a, &ann).await;
    let mut answered = 0;
    for _ in 0..40 {
        answered += i32::from(ask(&mut ws, json!({"op": "keys"})).await["ok"] == true);
    }
    assert!(answered < 20, "{answered} of 40 were answered");
}

#[tokio::test]
async fn a_request_the_server_cannot_read_is_told_so() {
    let a = arena("slimm-was-unreadable", 12).await;
    let ann = a.member("ann").await;
    let mut ws = open(&a, &ann).await;
    for bad in [
        json!({"op": "set", "key": "k"}),
        json!({"op": "dance"}),
        json!({"op": "get"}),
        json!({"op": "set", "key": "k", "d": 1, "ver": 1.5}),
    ] {
        assert_eq!(
            ask(&mut ws, bad.clone()).await["error"],
            "bad_request",
            "{bad}"
        );
    }
    let clock_id = json!({"t": "store", "id": 1_790_000_000_000_u64, "op": "keys"});
    send(&mut ws, clock_id).await;
    assert_eq!(next(&mut ws).await["id"], 1_790_000_000_000_u64);
}

#[tokio::test]
async fn a_removed_member_is_not_listed_until_they_are_let_back() {
    let a = arena("slimm-was-removed", 12).await;
    admin(&a.w).await;
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let store = &a.w.store;
    store
        .write_web_app_value(slot(&bo, true, "score"), Some("1"), None)
        .await
        .unwrap();
    let mut ws = open(&a, &ann).await;
    let count = |found: Value| found["entries"].as_array().unwrap().len();
    assert_eq!(count(list(&mut ws, json!({})).await), 1);
    store
        .remove_from_space(bo.user, ann.user, None)
        .await
        .unwrap();
    assert_eq!(count(list(&mut ws, json!({})).await), 0);
    store.restore_to_space(bo.user, ann.user).await.unwrap();
    assert_eq!(count(list(&mut ws, json!({})).await), 1);
}

#[tokio::test]
async fn data_goes_with_the_account_the_module_and_the_clear_button() {
    let a = arena("slimm-was-gone", 12).await;
    admin(&a.w).await;
    let (ann, bo) = (a.member("ann").await, a.member("bo").await);
    let store = &a.w.store;
    let write = |who: &Member| {
        let user = who.user;
        async move {
            let slot = WebAppSlot {
                module_id: "arena",
                user,
                shared: true,
                key: "k",
            };
            store
                .write_web_app_value(slot, Some("12"), None)
                .await
                .unwrap()
        }
    };
    write(&ann).await;
    write(&bo).await;
    store
        .set_web_app_save("arena", bo.user, Some("3"))
        .await
        .unwrap();
    let held = store.module_storage_usage().await.unwrap()["arena"];
    assert_eq!(
        (held.entries, held.member_entries, held.member_bytes),
        (0, 3, 7)
    );

    store.delete_account(ann.user).await.unwrap();
    assert_eq!(
        store.web_app_value(slot(&ann, true, "k")).await.unwrap(),
        None
    );
    assert_eq!(write(&ann).await, WebAppWrite::Gone);

    install_app(&a.w, "arena", 8, None).await;
    assert!(
        store
            .web_app_value(slot(&bo, true, "k"))
            .await
            .unwrap()
            .is_some()
    );
    assert_eq!(store.clear_module_storage("arena").await.unwrap(), Some(2));
    assert_eq!(
        store.web_app_value(slot(&bo, true, "k")).await.unwrap(),
        None
    );
    assert_eq!(store.web_app_save("arena", bo.user).await.unwrap(), None);

    write(&bo).await;
    store.uninstall_module("arena").await.unwrap();
    assert_eq!(
        store.web_app_value(slot(&bo, true, "k")).await.unwrap(),
        None
    );
    assert_eq!(write(&bo).await, WebAppWrite::Gone);
}
