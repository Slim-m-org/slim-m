// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever judges a rule while holding the turn to write is not held up by the writes that wait
//! for that turn, though they take every other connection.

use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::ids::InteractionId;
use slimm_server::permissions::Permissions;

use crate::support::app::TestApp;

/// Far above what a call takes, and below the five seconds a write waits for the lock.
const SOON: Duration = Duration::from_secs(3);

async fn write_plainly(app: &TestApp) {
    let nothing = InteractionId(uuid::Uuid::now_v7());
    let written = app.store.mark_interaction_answered(nothing).await;
    written.unwrap();
}

#[tokio::test]
async fn the_holder_reads_while_plain_writes_wait_for_it() {
    let app = TestApp::start("judging-reads").await;
    let turn = app.store.turn().await.unwrap();
    let writes = futures_util::future::join_all((0..12).map(|_| write_plainly(&app)));
    let judge = async {
        tokio::time::sleep(Duration::from_millis(200)).await;
        let held = turn.store().base_permissions(app.admin.id);
        let held = tokio::time::timeout(SOON, held).await;
        let held = held.expect("no connection to judge with").unwrap();
        assert!(held.contains(Permissions::ADMINISTRATOR));
        let nothing = InteractionId(uuid::Uuid::now_v7());
        let written = turn.store().mark_interaction_answered(nothing).await;
        // Refused at once, too, where it would otherwise wait in line behind itself.
        let turned = tokio::time::timeout(SOON, turn.store().turn()).await;
        assert!(turned.expect("waits for itself").is_err());
        drop(turn);
        written
    };
    let (_, written) = tokio::join!(writes, judge);
    assert!(written.is_err(), "a judge does not write");
}

/// Routes that judge in the turn, each of which has to answer soon.
async fn change_things(app: &TestApp, round: &str) {
    let admin = &app.admin.token;
    let person = app.member.id;
    let timed = async |method: &str, path: &str, body: Option<Value>| -> Value {
        loop {
            let from = Instant::now();
            let (status, said) = app.call(method, path, admin, body.clone()).await;
            // One account making every change here outruns its rate limit.
            if status == StatusCode::TOO_MANY_REQUESTS {
                tokio::time::sleep(Duration::from_secs(1)).await;
                continue;
            }
            assert!(status.is_success(), "{method} {path} {status} {said}");
            let took = from.elapsed();
            assert!(took < SOON, "{method} {path} {took:?}");
            return said;
        }
    };
    let role = timed(
        "POST",
        "/roles",
        Some(json!({"name": round, "permissions": 0})),
    )
    .await;
    let role = role["id"].as_str().unwrap().to_owned();
    let one = format!("/roles/{role}");
    let held = format!("/members/{person}/roles/{role}");
    let renamed = json!({"name": format!("{round} renamed")});
    timed("PATCH", &one, Some(renamed)).await;
    timed("PUT", &held, None).await;
    timed("DELETE", &held, None).await;
    let listed = timed("GET", "/roles", None).await;
    let order: Vec<&Value> = listed
        .as_array()
        .unwrap()
        .iter()
        .filter(|role| role["is_everyone"] == false)
        .map(|role| &role["id"])
        .collect();
    timed("PATCH", "/roles/reorder", Some(json!({"role_ids": order}))).await;
    let grant = format!("/roles/{role}/module-permissions/absent/use");
    timed("DELETE", &grant, None).await;
    timed("DELETE", &one, None).await;

    let member = |what: &str| format!("/members/{person}/{what}");
    let minute = json!({"duration_seconds": 60});
    timed("PUT", &member("timeout"), Some(minute)).await;
    timed("DELETE", &member("timeout"), None).await;
    timed(
        "PUT",
        &member("nickname"),
        Some(json!({"nickname": "Nick"})),
    )
    .await;
    timed("DELETE", &member("nickname"), None).await;
    timed("PUT", &member("removal"), None).await;
    timed("DELETE", &member("removal"), None).await;
    let several = json!({"user_ids": [person.to_string()], "duration_seconds": 60});
    timed("POST", "/members/bulk-timeout", Some(several)).await;

    let bot = json!({"username": round, "permissions": 0});
    let bot = timed("POST", "/bots", Some(bot)).await;
    let bot = format!("/bots/{}", bot["bot"]["user_id"].as_str().unwrap());
    let prefix = json!({"prefix": "?"});
    timed("PATCH", &format!("{bot}/prefix"), Some(prefix)).await;
    let none = json!({"permissions": 0});
    timed("PATCH", &format!("{bot}/permissions"), Some(none)).await;
    timed("POST", &format!("{bot}/revoke"), None).await;

    timed("POST", "/invites", Some(json!({}))).await;
    timed("POST", "/invites", Some(json!({"reuse": true}))).await;
}

#[tokio::test]
async fn judged_routes_answer_beside_plain_writes_and_with_one_connection() {
    let app = TestApp::start("judging-routes").await;
    let is_over = AtomicBool::new(false);
    let writes = futures_util::future::join_all((0..24).map(|_| async {
        while !is_over.load(Ordering::Relaxed) {
            write_plainly(&app).await;
        }
    }));
    let changes = async {
        change_things(&app, "first").await;
        is_over.store(true, Ordering::Relaxed);
    };
    tokio::join!(writes, changes);

    // One is left to read with, so whoever asks for a second while holding it has none.
    let mut taken = Vec::new();
    for _ in 1..app.store.pool_stats().max {
        taken.push(app.store.begin_read().await.unwrap());
    }
    change_things(&app, "second").await;
}

/// Every route that changes overwrites, each of which has to answer soon.
async fn change_overwrites(app: &TestApp, (channel, above, below): (&str, &str, &str)) {
    let admin = &app.admin.token;
    let person = app.member.id;
    let view = Permissions::VIEW_CHANNEL.bits();
    let row = json!({"allow": view, "deny": 0});
    let mut entry = row.clone();
    entry["kind"] = json!("member");
    entry["id"] = json!(person.to_string());
    let rows = json!({"overwrites": [entry]});
    let one = format!("/channels/{channel}/overwrites/member/{person}");
    let whole = |place: &str| format!("/{place}/overwrites");
    let sync = |place: &str| format!("/{place}/overwrites/sync");
    let (channel, above) = (format!("channels/{channel}"), format!("categories/{above}"));
    let below = format!("categories/{below}");
    for (method, path, body) in [
        ("PUT", one.clone(), Some(row)),
        ("DELETE", one, None),
        ("PUT", whole(&channel), Some(rows.clone())),
        ("PUT", whole(&above), Some(rows.clone())),
        ("POST", sync(&channel), None),
        ("PUT", whole(&below), Some(rows)),
        ("POST", sync(&below), None),
    ] {
        let from = Instant::now();
        let (status, said) = app.call(method, &path, admin, body).await;
        assert!(status.is_success(), "{method} {path} {status} {said}");
        assert!(
            from.elapsed() < SOON,
            "{method} {path} {:?}",
            from.elapsed()
        );
    }
}

#[tokio::test]
async fn overwrites_change_beside_plain_writes_and_with_one_connection() {
    let app = TestApp::start("judging-overwrites").await;
    let admin = &app.admin.token;
    let make = async |path: &str, body: Value| -> String {
        let (status, made) = app.call("POST", path, admin, Some(body)).await;
        assert!(status.is_success(), "{path} {made}");
        made["id"].as_str().unwrap().to_owned()
    };
    let above = make("/categories", json!({"name": "above"})).await;
    let below = make("/categories", json!({"name": "below", "parent_id": above})).await;
    let inside = json!({"name": "desk", "kind": "text", "category_id": above});
    let channel = make("/channels", inside).await;
    let places = (channel.as_str(), above.as_str(), below.as_str());
    let is_over = AtomicBool::new(false);
    let writes = futures_util::future::join_all((0..24).map(|_| async {
        while !is_over.load(Ordering::Relaxed) {
            write_plainly(&app).await;
        }
    }));
    let changes = async {
        change_overwrites(&app, places).await;
        is_over.store(true, Ordering::Relaxed);
    };
    tokio::join!(writes, changes);

    // One is left to read with, so whoever asks for a second while holding it has none.
    let mut taken = Vec::new();
    for _ in 1..app.store.pool_stats().max {
        taken.push(app.store.begin_read().await.unwrap());
    }
    change_overwrites(&app, places).await;
}
