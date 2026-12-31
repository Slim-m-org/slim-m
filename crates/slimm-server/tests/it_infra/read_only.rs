// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `SLIMM_READ_ONLY`: every writing route the server registers is walked and refused, unless it is
//! one of the few that sign in or out, take data away or delete one's own account.

use std::path::Path;

use axum::Router;
use futures_util::SinkExt;
use serde_json::{Value, json};
use slimm_server::ids::UserId;
use slimm_server::permissions::Permissions;
use slimm_server::store::TotpPolicy;
use tokio_tungstenite::tungstenite::Message;

use crate::support;
use support::app::call;
use support::openapi::{Method, extract_router_routes};

const ALLOWED: [(&str, &str); 17] = [
    ("POST", "/identity/proof"),
    ("POST", "/auth/login"),
    ("POST", "/auth/totp/verify"),
    ("POST", "/auth/refresh"),
    ("POST", "/auth/ws-ticket"),
    ("POST", "/auth/reset"),
    ("POST", "/admin/users/{user_id}/reset-code"),
    ("POST", "/host/page"),
    ("POST", "/auth/logout"),
    ("DELETE", "/devices/{device_id}"),
    ("DELETE", "/push"),
    ("DELETE", "/account"),
    ("POST", "/sync"),
    ("POST", "/exports/member"),
    ("POST", "/exports/space"),
    ("POST", "/downloads/links"),
    ("POST", "/me/space-list/open"),
];

fn concrete(path: &str) -> String {
    path.split('/')
        .map(|part| match part.starts_with('{') {
            true => "00000000-0000-0000-0000-000000000000",
            false => part,
        })
        .collect::<Vec<_>>()
        .join("/")
}

fn refused(body: &Value) -> bool {
    body["code"] == "read_only" || body["reason"] == "read_only"
}

#[tokio::test]
async fn every_writing_route_is_refused_unless_it_is_listed() {
    let (store, _guard) = support::new_store("slimm-read-only-walk").await;
    let admin = support::app::register_account(&store, "ada").await;
    let state = support::app::builder(store).space_lists(true).build();
    state.hub.set_read_only();
    let router = slimm_server::http::router(state);

    let manifest = Path::new(env!("CARGO_MANIFEST_DIR"));
    let writing = extract_router_routes(manifest)
        .into_iter()
        .filter(|route| !matches!(route.method, Method::Get | Method::Head | Method::Options));
    let mut walked = 0;
    let mut listed = 0;
    let mut wrong = Vec::new();
    // Signing out goes last, since it ends the session the others are asked with.
    let mut routes: Vec<_> = writing.collect();
    routes.sort_by_key(|route| route.path == "/auth/logout");
    for route in routes {
        let method = route.method.as_str();
        let allowed = ALLOWED.contains(&(method, route.path.as_str()));
        let uri = concrete(&route.path);
        let (status, body) = call(&router, method, &uri, Some(&admin.token), Some(json!({}))).await;
        if allowed {
            listed += 1;
        }
        if refused(&body) == allowed || (!allowed && status != 403) {
            wrong.push(format!("{method} {} answered {status} {body}", route.path));
        }
        walked += 1;
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    assert_eq!(listed, ALLOWED.len(), "an allowed route is gone");
    assert!(walked > 150, "only {walked} writing routes were found");
}

#[tokio::test]
async fn reading_signing_in_and_exporting_still_work() {
    let (store, _guard) = support::new_store("slimm-read-only-reads").await;
    let admin = support::app::register_account(&store, "ada").await;
    let state = support::app::state(store);
    state.hub.set_read_only();
    let router = slimm_server::http::router(state);

    let (status, version) = call(&router, "GET", "/version", None, None).await;
    assert_eq!(
        (status.as_u16(), &version["read_only"]),
        (200, &json!(true))
    );
    let (status, _) = call(&router, "GET", "/channels", Some(&admin.token), None).await;
    assert_eq!(status, 200);
    let login = json!({"username": "ada", "password": "a-strong-password-123"});
    let (status, body) = call(&router, "POST", "/auth/login", None, Some(login)).await;
    assert!(!refused(&body), "{status} {body}");
    let export = Some(json!({}));
    let (status, body) = call(
        &router,
        "POST",
        "/exports/member",
        Some(&admin.token),
        export,
    )
    .await;
    assert!(!refused(&body), "{status} {body}");
}

#[tokio::test]
async fn a_member_can_still_delete_their_own_account() {
    let (store, _guard) = support::new_store("slimm-read-only-leave").await;
    support::app::register_account(&store, "ada").await;
    let state = support::app::state(store.clone());
    let password = "a-strong-password-123";
    let hash = state.auth.hash_password(password.to_owned()).await.unwrap();
    let member = store.create_account("bo", "bo", &hash).await.unwrap();
    let token = store
        .open_session(member.id, "cli")
        .await
        .unwrap()
        .access_token;
    state.hub.set_read_only();
    let router = slimm_server::http::router(state);

    let body = Some(json!({"password": password}));
    let (status, body) = call(&router, "DELETE", "/account", Some(&token), body).await;
    assert_eq!(status, 204, "{body}");
    let left = store.live_user_id_by_username("bo").await.unwrap();
    assert!(left.is_none());
}

#[tokio::test]
async fn a_member_who_lost_their_password_gets_back_in() {
    let (store, _guard) = support::new_store("slimm-read-only-reset").await;
    let state = support::app::state(store.clone());
    let router = slimm_server::http::router(state.clone());
    let owner = register(&router, "ada", None).await;
    let invite = store
        .create_invite(UserId(owner.0.parse().unwrap()), None, None, None)
        .await
        .unwrap()
        .code;
    let member = register(&router, "bo", Some(invite)).await;
    state.hub.set_read_only();

    let issue = format!("/admin/users/{}/reset-code", member.0);
    let password = json!({ "password": PASSWORD });
    let (status, issued) = call(&router, "POST", &issue, Some(&owner.1), Some(password)).await;
    assert_eq!(status, 200, "{issued}");
    let reset = json!({"code": issued["code"], "new_password": "another-long-password"});
    let (status, body) = call(&router, "POST", "/auth/reset", None, Some(reset)).await;
    assert_eq!(status, 204, "{body}");
    let login = json!({"username": "bo", "password": "another-long-password", "device_name": "t"});
    let (status, body) = call(&router, "POST", "/auth/login", None, Some(login)).await;
    assert_eq!(status, 200, "{body}");
}

#[tokio::test]
async fn a_second_factor_is_set_up_only_while_the_space_demands_one() {
    let (store, _guard) = support::new_store("slimm-read-only-factor").await;
    let state = support::app::state(store.clone());
    let router = slimm_server::http::router(state.clone());
    let owner = register(&router, "ada", None).await;
    state.hub.set_read_only();
    let body = json!({"password": PASSWORD, "code": "000000"});
    let ask = |path| call(&router, "POST", path, Some(&owner.1), Some(body.clone()));

    for path in ["/auth/totp/enrol", "/auth/totp/confirm"] {
        let (_, answer) = ask(path).await;
        assert!(refused(&answer), "{path}: {answer}");
    }
    store
        .set_totp_policy(TotpPolicy::RequiredForElevated)
        .await
        .unwrap();
    let (status, enrolment) = ask("/auth/totp/enrol").await;
    assert_eq!(status, 200, "{enrolment}");
    let (_, answer) = ask("/auth/totp/confirm").await;
    assert!(!refused(&answer), "{answer}");
}

const PASSWORD: &str = "a-strong-password-123";

/// The new account's id and access token.
async fn register(router: &Router, name: &str, invite: Option<String>) -> (String, String) {
    let body = json!({
        "username": name, "display_name": name, "password": PASSWORD,
        "device_name": "t", "invite_code": invite,
    });
    let (status, body) = call(router, "POST", "/auth/register", None, Some(body)).await;
    assert!(status.is_success(), "{status} {body}");
    let of = |key: &str| body[key].as_str().unwrap().to_owned();
    (of("user_id"), of("access_token"))
}

#[tokio::test]
async fn the_bot_api_is_refused_in_its_own_shape() {
    let (store, _guard) = support::new_store("slimm-read-only-bots").await;
    let owner = support::app::register_id(&store, "owner").await;
    let made = store.create_bot("helper", "helper", Permissions::NONE, owner);
    made.await.unwrap();
    let state = support::app::state(store);
    state.hub.set_read_only();
    let router = slimm_server::http::router(state);

    for (method, path) in [
        ("POST", "/api/v10/channels/1/messages"),
        ("PUT", "/api/v10/applications/1/commands"),
        ("DELETE", "/api/channels/1"),
        ("POST", "/api/webhooks/1/token"),
    ] {
        let (status, body) = call(&router, method, path, None, Some(json!({}))).await;
        assert_eq!(status, 403, "{method} {path}: {body}");
        assert_eq!(body["reason"], "read_only", "{method} {path}: {body}");
    }
}

#[tokio::test]
async fn a_socket_still_answers_a_ping_and_refuses_a_command() {
    let (store, _guard) = support::new_store("slimm-read-only-socket").await;
    let ticket = support::ws::ticket_only(&store, "ada").await;
    let state = support::app::state(store);
    state.hub.set_read_only();
    let addr = support::ws::serve(state).await;
    let mut ws = support::ws::connect(addr, &ticket).await;

    let typing = json!({"type": "typing", "channel_id": "00000000-0000-0000-0000-000000000000"});
    ws.send(Message::Text(typing.to_string())).await.unwrap();
    let error = support::ws::read_frame_of_type(&mut ws, "error").await;
    assert_eq!(error["message"], "read_only");
    ws.send(Message::Text(json!({"type": "ping"}).to_string()))
        .await
        .unwrap();
    support::ws::read_frame_of_type(&mut ws, "pong").await;
}
