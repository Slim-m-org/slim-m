// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Somebody who comes back after a ban waits for approval, without being told why, and nobody
//! else is held up by it.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::data_key::DataKey;
use slimm_server::store::Store;

use super::{From, Person, Space, space};
use crate::support::app;
use crate::support::totp_clock::now_ms;

const DAY: i64 = 24 * 60 * 60 * 1000;

fn at<'a>(address: &'a str, install: &'a str) -> From<'a> {
    From {
        address: Some(address),
        install: Some(install),
        invite: None,
    }
}

/// A Space that looks out for returning people.
async fn watching(prefix: &str) -> Space {
    let space = space(prefix).await;
    space.checks(json!({"returning": "auto"})).await;
    space
}

async fn banned(space: &Space, from: From<'_>) -> Person {
    let robin = space.join("robin", from).await;
    space.ban(&robin).await;
    robin
}

/// The same Space with every budget full again.
fn fresh(space: &mut Space) {
    space.app = app::app(space.store.clone());
}

#[tokio::test]
async fn the_same_address_or_device_waits_and_nobody_else_does() {
    let space = watching("return-basic").await;
    banned(&space, at("8.8.4.4", "install-robin")).await;
    let by_address = space.join("one", at("8.8.4.4", "install-one")).await;
    let by_device = space.join("two", at("8.8.4.5", "install-robin")).await;
    let other = space.join("three", at("8.8.4.6", "install-three")).await;
    assert_eq!(space.reasons(&by_address).await, json!(["returning"]));
    assert_eq!(space.reasons(&by_device).await, json!(["returning"]));
    assert!(space.is_in(&other).await);
    space.accept(&by_address).await;
    assert!(space.is_in(&by_address).await);
}

#[tokio::test]
async fn the_person_reads_the_same_as_anybody_who_waits_for_approval() {
    let space = watching("return-words").await;
    space.checks(json!({"approval": true})).await;
    let plain = space.join("plain", at("8.8.4.7", "install-plain")).await;
    space
        .checks(json!({"approval": false, "returning": "on"}))
        .await;
    let plain_again = space.join("robin", at("8.8.4.4", "install-robin")).await;
    space.ban(&plain_again).await;
    let back = space.join("back", at("8.8.4.4", "install-robin")).await;
    space.checks(json!({"approval": true})).await;
    let plain = match space.is_in(&plain).await {
        true => space.join("plain2", at("8.8.4.8", "install-plain2")).await,
        false => plain,
    };

    let mut told = Vec::new();
    for person in [&plain, &back] {
        let mut routes = Vec::new();
        for route in [
            "/join/status",
            "/me",
            "/members",
            "/channels",
            "/space/rules",
        ] {
            let (status, mut body) = space.ask(&person.token, ("GET", route), None).await;
            if route == "/me" {
                body = json!(body.as_object().unwrap().keys().collect::<Vec<_>>());
            }
            if let Some(times) = body.as_object_mut() {
                times.remove("since");
                times.remove("expires_at");
            }
            routes.push((status, body));
        }
        told.push(routes);
    }
    assert_eq!(told[0], told[1]);
    let words = format!("{:?}", told[1]);
    for word in ["return", "banned", "recogni", "mark"] {
        assert!(!words.contains(word), "{word}: {words}");
    }
}

#[tokio::test]
async fn an_ipv6_home_counts_as_one_and_its_neighbour_does_not() {
    let space = watching("return-v6").await;
    banned(&space, at("2606:4700:1:2::10", "install-robin")).await;
    let same = space
        .join("same", at("2606:4700:1:2:9:9:9:9", "install-a"))
        .await;
    let next = space
        .join("next", at("2606:4700:1:3::10", "install-b"))
        .await;
    assert_eq!(space.reasons(&same).await, json!(["returning"]));
    assert!(space.is_in(&next).await);
}

#[tokio::test]
async fn a_mark_that_fits_many_members_counts_for_nothing() {
    let mut space = watching("return-school").await;
    let installs: Vec<String> = (0..5).map(|n| format!("install-{n}")).collect();
    for install in &installs {
        space.join(install, at("8.8.4.4", install)).await;
    }
    fresh(&mut space);
    banned(&space, at("8.8.4.4", "install-robin")).await;
    let pupil = space.join("pupil", at("8.8.4.4", "install-pupil")).await;
    assert!(space.is_in(&pupil).await);
    let same_phone = space.join("again", at("8.8.4.4", "install-robin")).await;
    assert_eq!(space.reasons(&same_phone).await, json!(["returning"]));
}

#[tokio::test]
async fn waiting_accounts_never_wear_a_mark_out() {
    let mut space = watching("return-worn").await;
    banned(&space, at("8.8.4.4", "install-robin")).await;
    for n in 0..7 {
        let name = format!("try{n}");
        let install = format!("install-{n}");
        let tried = space.join(&name, at("8.8.4.4", &install)).await;
        assert!(!space.is_in(&tried).await, "try {n}");
    }
    fresh(&mut space);
    let last = space.join("last", at("8.8.4.4", "install-last")).await;
    assert_eq!(space.reasons(&last).await, json!(["returning"]));
}

#[tokio::test]
async fn an_address_that_names_nobody_makes_no_mark() {
    let space = watching("return-private").await;
    for (n, address) in ["127.0.0.1", "10.1.2.3", "100.64.0.9", "fd00::1"]
        .into_iter()
        .enumerate()
    {
        let (first, second) = (format!("a{n}"), format!("b{n}"));
        let (one, two) = (format!("install-a{n}"), format!("install-b{n}"));
        let gone = space.join(&first, at(address, &one)).await;
        space.ban(&gone).await;
        let next = space.join(&second, at(address, &two)).await;
        assert!(space.is_in(&next).await, "{address}");
    }
}

#[tokio::test]
async fn a_forged_header_neither_marks_nor_hides_anybody() {
    let space = watching("return-header").await;
    banned(&space, at("8.8.4.4", "install-robin")).await;
    let body = json!({ "username": "sly", "password": "hunter2hunter2", "device_name": "cli" });
    let mut request = app::request("POST", "/auth/register", None, Some(body));
    request
        .headers_mut()
        .insert("x-forwarded-for", "9.9.9.9".parse().unwrap());
    let peer: std::net::SocketAddr = "8.8.4.4:4000".parse().unwrap();
    request
        .extensions_mut()
        .insert(axum::extract::ConnectInfo(peer));
    let response = tower::ServiceExt::oneshot(space.app.clone(), request)
        .await
        .unwrap();
    assert_eq!(response.status(), StatusCode::OK);
    assert_eq!(space.requests().await[0]["reasons"], json!(["returning"]));
}

#[tokio::test]
async fn it_ends_after_thirty_days_with_an_unban_and_when_turned_off() {
    let space = watching("return-ends").await;
    let robin = banned(&space, at("8.8.4.4", "install-robin")).await;
    sqlx::query("UPDATE join_marks SET banned_at = ? WHERE banned_at IS NOT NULL")
        .bind(now_ms() - 30 * DAY - 1)
        .execute(&space.pool)
        .await
        .unwrap();
    let after = space.join("after", at("8.8.4.4", "install-after")).await;
    assert!(space.is_in(&after).await);
    let banned_marks = "SELECT COUNT(*) FROM join_marks WHERE banned_at IS NOT NULL";
    assert_eq!(space.count(banned_marks).await, 2);
    space.store.sweep_join_marks(now_ms()).await.unwrap();
    assert_eq!(space.count(banned_marks).await, 0);

    let sam = space.join("sam", at("8.8.4.9", "install-sam")).await;
    space.ban(&sam).await;
    let route = format!("/members/{}/removal", sam.id);
    space.ask(&space.owner, ("DELETE", &route), None).await;
    let kin = space.join("kin", at("8.8.4.9", "install-kin")).await;
    assert!(space.is_in(&kin).await, "an unban ends it");

    space.ban(&sam).await;
    let waits = space.join("waits", at("8.8.4.9", "install-waits")).await;
    assert!(!space.is_in(&waits).await);
    let body = space.checks(json!({"returning": "off"})).await;
    assert_eq!(body["returning_active"], false);
    assert!(space.is_in(&waits).await);
    assert_eq!(space.count("SELECT COUNT(*) FROM join_marks").await, 0);
    let _ = robin;
}

#[tokio::test]
async fn it_is_off_until_chosen_and_an_invite_never_waives_it() {
    let space = space("return-policy").await;
    let read = async || {
        let (_, body) = space
            .ask(&space.owner, ("GET", "/space/join-checks"), None)
            .await;
        (body["returning"].clone(), body["returning_active"].clone())
    };
    assert_eq!(read().await, (json!("off"), json!(false)));
    space.checks(json!({"returning": "auto"})).await;
    assert_eq!(read().await, (json!("auto"), json!(true)));
    space.policy("invite").await;
    assert_eq!(read().await, (json!("auto"), json!(false)));
    space.checks(json!({"returning": "on"})).await;
    assert_eq!(read().await, (json!("on"), json!(true)));

    let invite = space.invite_by(&space.owner).await;
    let with = |install| From {
        invite: Some(&invite),
        ..at("8.8.4.4", install)
    };
    let robin = space.join("robin", with("install-robin")).await;
    space.ban(&robin).await;
    let invite = space.invite_by(&space.owner).await;
    let from = From {
        invite: Some(&invite),
        ..at("8.8.4.4", "install-new")
    };
    let back = space.join("back", from).await;
    assert_eq!(space.reasons(&back).await, json!(["returning"]));
}

#[tokio::test]
async fn a_trial_account_is_recognised_like_any_other() {
    let space = watching("return-trial").await;
    let change = Some(json!({"trial_accounts": true}));
    let (status, why) = space
        .ask(&space.owner, ("PATCH", "/space/settings"), change)
        .await;
    assert_eq!(status, StatusCode::OK, "{why}");
    banned(&space, at("8.8.4.4", "install-robin")).await;
    let new = Some(json!({"allow_trial": true}));
    let (status, invite) = space.ask(&space.owner, ("POST", "/invites"), new).await;
    assert_eq!(status, StatusCode::OK, "{invite}");
    let invite = invite["code"].as_str().unwrap();
    let body = json!({"username": "guest", "device_name": "cli", "invite_code": invite,
        "install_id": "install-guest"});
    let (status, body) = space.post_from("/auth/trial", Some("8.8.4.4"), body).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let waiting = space.requests().await;
    assert_eq!(waiting[0]["reasons"], json!(["returning"]));
    assert_eq!(waiting[0]["is_trial"], true);
}

#[tokio::test]
async fn a_sign_in_before_the_ban_is_remembered_and_a_deleted_account_is_forgotten() {
    let space = watching("return-sign-in").await;
    let robin = space.join("robin", at("8.8.4.4", "install-robin")).await;
    let body = json!({"username": "robin", "password": "hunter2hunter2", "device_name": "cli",
        "install_id": "install-second"});
    let (status, why) = space.post_from("/auth/login", Some("8.8.4.20"), body).await;
    assert_eq!(status, StatusCode::OK, "{why}");
    space.ban(&robin).await;
    let back = space.join("back", at("8.8.4.20", "install-back")).await;
    assert_eq!(space.reasons(&back).await, json!(["returning"]));

    let status = space
        .answer(&space.owner, &back.id, "decline", Some(json!({})))
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let left: i64 = sqlx::query_scalar("SELECT COUNT(*) FROM join_marks WHERE user_id = ?")
        .bind(uuid::Uuid::parse_str(&back.id).unwrap())
        .fetch_one(&space.pool)
        .await
        .unwrap();
    assert_eq!(left, 0);
}

#[tokio::test]
async fn no_route_gives_a_mark_away() {
    let space = watching("return-secret").await;
    banned(&space, at("8.8.4.4", "install-robin")).await;
    let back = space.join("back", at("8.8.4.4", "install-back")).await;
    let tags: Vec<Vec<u8>> = sqlx::query_scalar("SELECT tag FROM join_marks")
        .fetch_all(&space.pool)
        .await
        .unwrap();
    assert!(!tags.is_empty());
    for (token, route) in [
        (&space.owner, "/join/requests"),
        (&space.owner, "/space/join-checks"),
        (&space.owner, "/members/removed"),
        (&space.owner, "/space/audit"),
        (&back.token, "/join/status"),
    ] {
        let (_, body) = space.ask(token, ("GET", route), None).await;
        let text = body.to_string();
        assert!(
            !text.contains("8.8.4") && !text.contains("install-"),
            "{route}: {text}"
        );
        let shown = tags.iter().any(|tag| text.contains(&hex(tag)));
        assert!(!shown, "{route}");
    }
    let plain: Value = json!(tags);
    assert!(!plain.to_string().contains("8.8.4.4"));
}

/// The key lies sealed in the database, which alone cannot be used to try an address.
#[tokio::test]
async fn a_mark_takes_the_data_key_and_a_new_one_starts_over() {
    let key = DataKey::ephemeral();
    let mut space = space("return-key").await;
    space.store = Store::new(space.pool.clone()).with_data_key(key.clone());
    fresh(&mut space);
    space.checks(json!({"returning": "on"})).await;
    banned(&space, at("8.8.4.4", "install-robin")).await;
    let kept: String =
        sqlx::query_scalar("SELECT value FROM server_meta WHERE key = 'join_marks_key'")
            .fetch_one(&space.pool)
            .await
            .unwrap();
    assert!(DataKey::is_sealed(&kept));
    assert_eq!(space.count("SELECT COUNT(*) FROM join_marks").await, 2);

    let restarted = async |space: &mut Space, key: &DataKey, name: &str| {
        space.store = Store::new(space.pool.clone()).with_data_key(key.clone());
        fresh(space);
        let install = format!("install-{name}");
        let back = space.join(name, at("8.8.4.4", &install)).await;
        space.is_in(&back).await
    };
    assert!(
        !restarted(&mut space, &key, "same").await,
        "marks outlive a restart"
    );
    let lost = DataKey::ephemeral();
    assert!(restarted(&mut space, &lost, "other").await);
    let old = "SELECT COUNT(*) FROM join_marks WHERE banned_at IS NOT NULL";
    assert_eq!(space.count(old).await, 0, "hashes of a lost key are gone");
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}
