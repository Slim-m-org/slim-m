// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot's picture, banner, call tile picture and colour: set by its own token on `/me`, or on
//! `/bots/{bot_id}` by somebody who may change the bot's other settings.

use std::time::Duration;

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use serde_json::{Value, json};
use slimm_server::http;
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use tower::ServiceExt;

use crate::support;
use support::app::{call_as, json_body_or_null, register_token_id as register};
use support::images::{animated_gif, png, small_png};
use support::ws::{Client, connect, read_frame_skipping_presence_timed, serve, user_ticket};

const KINDS: [&str; 3] = ["avatar", "banner", "call-tile-picture"];
const MAX_BYTES: usize = 2 * 1024 * 1024;

/// The profile field that holds the version of a picture of `kind`.
fn version_field(kind: &str) -> String {
    format!("{}_updated_at", kind.replace('-', "_"))
}

async fn send(
    app: &Router,
    method: &str,
    uri: &str,
    token: &str,
    bytes: Vec<u8>,
) -> (StatusCode, Value) {
    let request = Request::builder()
        .method(method)
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .body(Body::from(bytes))
        .unwrap();
    let response = app.clone().oneshot(request).await.unwrap();
    let status = response.status();
    (status, json_body_or_null(response).await)
}

async fn ok(app: &Router, method: &str, uri: &str, token: &str, body: Option<Value>) -> Value {
    let (status, body) = call_as(app, method, uri, token, body).await;
    assert!(status.is_success(), "{method} {uri}: {status} {body}");
    body
}

async fn make_bot(app: &Router, root: &str, name: &str, permissions: i64) -> (String, String) {
    let body = json!({ "username": name, "permissions": permissions });
    let created = ok(app, "POST", "/bots", root, Some(body)).await;
    (
        created["bot"]["user_id"].as_str().unwrap().to_owned(),
        created["token"].as_str().unwrap().to_owned(),
    )
}

async fn role(app: &Router, root: &str, name: &str, permissions: Permissions) -> String {
    let body = json!({ "name": name, "permissions": permissions.bits() });
    let created = ok(app, "POST", "/roles", root, Some(body)).await;
    created["id"].as_str().unwrap().to_owned()
}

async fn profile(app: &Router, token: &str, user: &str) -> Value {
    ok(app, "GET", &format!("/users/{user}"), token, None).await
}

async fn profile_changed(ws: &mut Client, user: &str) {
    loop {
        let frame = read_frame_skipping_presence_timed(ws).await;
        if frame["type"] == "profile.changed" {
            assert_eq!(frame["user_id"], user);
            return;
        }
    }
}

#[tokio::test]
async fn a_bot_sets_replaces_and_removes_its_own_picture_and_banner_and_others_hear_it() {
    let (store, _guard) = support::new_store("slimm-bot-look-own").await;
    let (root, _) = register(&store, "root").await;
    let state = support::app::state(store.clone());
    let app = http::router(state.clone());
    let (bot, token) = make_bot(&app, &root, "jelly", 0).await;
    let (_, ticket, _) = user_ticket(&store, "watcher").await;
    let mut watcher = connect(serve(state).await, &ticket).await;

    for kind in KINDS {
        let uri = format!("/me/{kind}");
        let field = version_field(kind);
        for bytes in [small_png(), png(32, 32, b"second")] {
            let (status, body) = send(&app, "POST", &uri, &token, bytes).await;
            assert_eq!(status, StatusCode::OK, "{uri}: {body}");
            assert!(body[&field].is_i64(), "{uri}: {body}");
            profile_changed(&mut watcher, &bot).await;
        }
        let (status, _) = send(&app, "DELETE", &uri, &token, Vec::new()).await;
        assert_eq!(status, StatusCode::NO_CONTENT, "{uri}");
        profile_changed(&mut watcher, &bot).await;
        assert!(profile(&app, &root, &bot).await[&field].is_null());
    }

    let (status, body) = send(&app, "POST", "/me/banner", &token, animated_gif()).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    profile_changed(&mut watcher, &bot).await;
    let (status, body) = send(&app, "POST", "/me/avatar", &token, animated_gif()).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"], "avatar must be a still image");

    let colour = json!({ "profile_color_rgb": 0x0012_3456 });
    ok(&app, "PATCH", "/me", &token, Some(colour)).await;
    profile_changed(&mut watcher, &bot).await;
    assert_eq!(
        profile(&app, &root, &bot).await["profile_color_rgb"],
        0x0012_3456
    );

    let look = json!({ "profile_ring": false, "call_tile": "plain" });
    ok(&app, "PATCH", "/me", &token, Some(look)).await;
    profile_changed(&mut watcher, &bot).await;
    let seen = profile(&app, &root, &bot).await;
    assert_eq!(seen["profile_ring"], false);
    assert_eq!(seen["call_tile"], "plain");
}

#[tokio::test]
async fn a_bots_picture_has_the_limits_a_persons_has_on_both_routes() {
    let (store, _guard) = support::new_store("slimm-bot-look-limits").await;
    let (root, _) = register(&store, "root").await;
    let mut app = support::app::app(store.clone());
    let (bot, token) = make_bot(&app, &root, "jelly", 0).await;

    for kind in KINDS {
        // A limiter of its own for each: together they are more uploads than a minute has.
        app = support::app::app(store.clone());
        for (uri, caller) in [
            (format!("/me/{kind}"), &token),
            (format!("/bots/{bot}/{kind}"), &root),
        ] {
            let pdf = b"%PDF-1.7 not a picture".to_vec();
            for (bytes, expected) in [
                (pdf, StatusCode::BAD_REQUEST),
                (Vec::new(), StatusCode::BAD_REQUEST),
                (png(5000, 10, b""), StatusCode::BAD_REQUEST),
                (vec![0; MAX_BYTES + 1], StatusCode::PAYLOAD_TOO_LARGE),
            ] {
                let (status, body) = send(&app, "POST", &uri, caller, bytes).await;
                assert_eq!(status, expected, "{uri}: {body}");
            }
        }
    }
    let seen = profile(&app, &root, &bot).await;
    for kind in KINDS {
        assert!(seen[version_field(kind)].is_null(), "{kind}");
    }
}

struct Ranks {
    app: Router,
    store: Store,
    pool: sqlx::SqlitePool,
    owner: (String, String),
    member: (String, String),
    low_manager: (String, String),
    high_manager: (String, String),
    bot: (String, String),
    other_bot: (String, String),
    _guard: support::TestDbGuard,
}

/// Roles top to bottom: `above`, `tall` (the bot's), `below`.
async fn ranks() -> Ranks {
    let (store, pool, guard) = support::new_store_with_pool("slimm-bot-look-rights").await;
    let app = support::app::app(store.clone());
    let owner = register(&store, "owner").await;
    let member = register(&store, "member").await;
    let low_manager = register(&store, "low").await;
    let high_manager = register(&store, "high").await;
    let above = role(&app, &owner.0, "above", Permissions::MANAGE_SERVER).await;
    let tall = role(&app, &owner.0, "tall", Permissions::NONE).await;
    let below = role(&app, &owner.0, "below", Permissions::MANAGE_SERVER).await;
    let admin = store.list_roles().await.unwrap();
    let admin = admin.iter().find(|r| r.name == "admin").unwrap().id;
    let order = json!({ "role_ids": [admin.to_string(), above, tall, below] });
    ok(&app, "PATCH", "/roles/reorder", &owner.0, Some(order)).await;
    let bot = make_bot(&app, &owner.0, "jelly", 0).await;
    let strong = Permissions::MANAGE_SERVER.bits();
    let other_bot = make_bot(&app, &owner.0, "other", strong).await;
    for (user, held) in [
        (&high_manager.1, &above),
        (&low_manager.1, &below),
        (&bot.0, &tall),
    ] {
        let uri = format!("/members/{user}/roles/{held}");
        ok(&app, "PUT", &uri, &owner.0, None).await;
    }
    Ranks {
        app,
        store,
        pool,
        owner,
        member,
        low_manager,
        high_manager,
        bot,
        other_bot,
        _guard: guard,
    }
}

impl Ranks {
    /// Every picture route for `target`, as `token`, expecting an upload to answer `status`.
    async fn expect(&self, who: &str, token: &str, target: &str, status: StatusCode) {
        for kind in KINDS {
            let uri = format!("/bots/{target}/{kind}");
            let (got, body) = send(&self.app, "POST", &uri, token, small_png()).await;
            assert_eq!(got, status, "{who} POST {uri}: {body}");
            let (got, body) = send(&self.app, "DELETE", &uri, token, Vec::new()).await;
            let deleted = if status == StatusCode::OK {
                StatusCode::NO_CONTENT
            } else {
                status
            };
            assert_eq!(got, deleted, "{who} DELETE {uri}: {body}");
        }
    }

    async fn audit_actions(&self) -> Vec<Value> {
        let log = ok(&self.app, "GET", "/space/audit-log", &self.owner.0, None).await;
        let rows = log.as_array().or_else(|| log["changes"].as_array());
        rows.unwrap()
            .iter()
            .filter(|row| {
                let action = row["action"].as_str().unwrap();
                ["bot.avatar", "bot.banner", "bot.call_tile"]
                    .iter()
                    .any(|name| action.starts_with(name))
            })
            .cloned()
            .collect()
    }
}

#[tokio::test]
async fn only_somebody_who_manages_the_bot_sets_its_look_and_each_change_is_logged() {
    let r = ranks().await;
    let bot = r.bot.0.as_str();

    r.expect("member", &r.member.0, bot, StatusCode::FORBIDDEN)
        .await;
    r.expect(
        "manager below the bot",
        &r.low_manager.0,
        bot,
        StatusCode::FORBIDDEN,
    )
    .await;
    r.expect("the bot itself", &r.bot.1, bot, StatusCode::FORBIDDEN)
        .await;
    r.expect("another bot", &r.other_bot.1, bot, StatusCode::FORBIDDEN)
        .await;
    let (status, refused) = send(
        &r.app,
        "POST",
        &format!("/bots/{bot}/avatar"),
        &r.low_manager.0,
        small_png(),
    )
    .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(refused["code"], "role_hierarchy", "{refused}");
    for person in [&r.member.1, &r.owner.1] {
        r.expect(
            "owner on a person",
            &r.owner.0,
            person,
            StatusCode::NOT_FOUND,
        )
        .await;
    }
    assert!(r.audit_actions().await.is_empty());

    r.expect(
        "manager above the bot",
        &r.high_manager.0,
        bot,
        StatusCode::OK,
    )
    .await;
    r.expect("owner", &r.owner.0, bot, StatusCode::OK).await;

    let rows = r.audit_actions().await;
    assert_eq!(rows.len(), 12, "{rows:?}");
    assert!(rows.iter().all(|row| row["target_id"] == bot), "{rows:?}");
    for action in [
        "bot.avatar",
        "bot.avatar_remove",
        "bot.banner",
        "bot.banner_remove",
        "bot.call_tile_picture",
        "bot.call_tile_picture_remove",
    ] {
        assert!(rows.iter().any(|row| row["action"] == action), "{action}");
    }
}

#[tokio::test]
async fn a_connectors_account_and_a_removed_bot_are_refused() {
    let r = ranks().await;
    let (other, _) = &r.other_bot;
    sqlx::query("UPDATE users SET connector_principal = 1 WHERE username = 'other'")
        .execute(&r.pool)
        .await
        .unwrap();
    r.expect(
        "owner on a connector",
        &r.owner.0,
        other,
        StatusCode::NOT_FOUND,
    )
    .await;

    let bot = r.bot.0.as_str();
    let uri = format!("/bots/{bot}/revoke");
    ok(&r.app, "POST", &uri, &r.owner.0, None).await;
    r.expect("owner on a revoked bot", &r.owner.0, bot, StatusCode::OK)
        .await;

    let bot_id = UserId(uuid::Uuid::parse_str(bot).unwrap());
    let owner_id = UserId(uuid::Uuid::parse_str(&r.owner.1).unwrap());
    r.store
        .remove_from_space(bot_id, owner_id, None)
        .await
        .unwrap();
    r.expect(
        "owner on a removed bot",
        &r.owner.0,
        bot,
        StatusCode::CONFLICT,
    )
    .await;
}

#[tokio::test]
async fn an_upload_for_a_bot_deleted_while_it_waited_answers_404_and_leaves_no_file() {
    for kind in KINDS {
        let (store, _guard) = support::new_store("slimm-bot-look-deleted").await;
        let (root, _) = register(&store, "root").await;
        let state = support::app::state(store);
        let app = http::router(state.clone());
        let (bot, _) = make_bot(&app, &root, "jelly", 0).await;

        let held = state.media.profile_guard().await;
        let (waiting, token, uri) = (app.clone(), root.clone(), format!("/bots/{bot}/{kind}"));
        let upload =
            tokio::spawn(async move { send(&waiting, "POST", &uri, &token, small_png()).await });
        tokio::time::sleep(Duration::from_millis(300)).await;
        let uri = format!("/members/{bot}/account");
        ok(&app, "DELETE", &uri, &root, None).await;
        drop(held);

        let (status, body) = upload.await.unwrap();
        assert_eq!(status, StatusCode::NOT_FOUND, "{kind}: {body}");
        let left = state.media.profile_files().await.unwrap();
        assert!(left.is_empty(), "{kind}: {left:?}");
    }
}

#[tokio::test]
async fn a_picture_is_cached_for_good_only_at_the_address_of_the_version_it_has() {
    let (store, _guard) = support::new_store("slimm-bot-look-cache").await;
    let (root, root_id) = register(&store, "root").await;
    let app = support::app::app(store);
    for kind in KINDS {
        let (status, body) = send(&app, "POST", &format!("/me/{kind}"), &root, small_png()).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        let version = body[version_field(kind)].as_i64().unwrap();
        let plain = format!("/users/{root_id}/{kind}");
        for (uri, expected) in [
            (plain.clone(), "private, no-cache"),
            (format!("{plain}?v={}", version - 1), "private, no-cache"),
            (format!("{plain}?v=junk"), "private, no-cache"),
            (
                format!("{plain}?v={version}"),
                "private, max-age=31536000, immutable",
            ),
        ] {
            let request = Request::builder()
                .uri(&uri)
                .header("authorization", format!("Bearer {root}"))
                .body(Body::empty())
                .unwrap();
            let response = app.clone().oneshot(request).await.unwrap();
            assert_eq!(response.status(), StatusCode::OK, "{uri}");
            assert_eq!(response.headers()["cache-control"], expected, "{uri}");
        }
    }
}
