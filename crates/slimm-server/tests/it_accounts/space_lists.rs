// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The sealed list of Spaces (decision 0174): kept only where the operator said so, only its owner
//! reaches it, starting one takes the password, reading it back the password or the key's proof, a
//! write from an older copy is refused, the other devices hear of a change, and it goes when it is
//! switched off and when the account is deleted.

use std::time::Duration;

use axum::http::StatusCode;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use slimm_server::http::AppState;
use slimm_server::store::{MAX_SPACE_LIST_BYTES, NewSpaceList, Store};
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::Message as WsMessage;

use crate::support;
use support::app::call;
use support::exports::{account, world};
use support::ws::{Client, serve};

const PATH: &str = "/me/space-list";
const OPEN: &str = "/me/space-list/open";
const PASSWORD: &str = "correct horse battery";
/// What only a device with the key can show; the tests let every list have the same one.
const PROOF: [u8; 32] = [7; 32];

struct Rig {
    state: AppState,
    store: Store,
    _guard: support::TestDbGuard,
}

async fn rig() -> Rig {
    let (store, guard) = support::new_store("slimm-space-list-test").await;
    Rig {
        state: support::app::builder(store.clone())
            .space_lists(true)
            .build(),
        store,
        _guard: guard,
    }
}

impl Rig {
    async fn call(
        &self,
        method: &str,
        uri: &str,
        token: &str,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let app = slimm_server::http::router(self.state.clone());
        call(&app, method, uri, Some(token), body).await
    }

    async fn put(&self, token: &str, body: Value) -> (StatusCode, Value) {
        self.call("PUT", PATH, token, Some(body)).await
    }

    async fn sealed(&self, token: &str) -> Value {
        let proof = json!({ "proof": BASE64.encode(PROOF) });
        let (status, body) = self.call("POST", OPEN, token, Some(proof)).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }

    /// Signs in on one more device.
    async fn sign_in(&self, name: &str, device: &str) -> String {
        let app = slimm_server::http::router(self.state.clone());
        let (status, body) = call(
            &app,
            "POST",
            "/auth/login",
            None,
            Some(json!({ "username": name, "password": PASSWORD, "device_name": device })),
        )
        .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["access_token"].as_str().unwrap().to_owned()
    }

    async fn alice(&self) -> String {
        let hash = self
            .state
            .auth
            .hash_password(PASSWORD.to_owned())
            .await
            .unwrap();
        self.store
            .create_account("alice", "Alice", &hash)
            .await
            .unwrap();
        self.sign_in("alice", "Phone").await
    }

    async fn socket(&self, addr: std::net::SocketAddr, token: &str) -> Client {
        let ctx = self.store.authenticate(token).await.unwrap().unwrap();
        let ticket = self.store.mint_ws_ticket(&ctx).await.unwrap().0;
        let (mut ws, _) = connect_async(format!("ws://{addr}/ws")).await.unwrap();
        let hello = json!({ "type": "hello", "ticket": ticket, "protocol": 1 });
        ws.send(WsMessage::Text(hello.to_string())).await.unwrap();
        while let Some(Ok(WsMessage::Text(text))) = ws.next().await {
            if text.contains("\"hello\"") {
                return ws;
            }
        }
        panic!("no hello ack");
    }
}

fn start(bytes: &[u8]) -> Value {
    json!({ "sealed": BASE64.encode(bytes), "proof": BASE64.encode(PROOF), "password": PASSWORD })
}

/// The `space_list.changed` frames that arrive before the socket goes quiet.
async fn told(ws: &mut Client) -> Vec<String> {
    let mut found = Vec::new();
    while let Ok(Some(Ok(WsMessage::Text(text)))) =
        tokio::time::timeout(Duration::from_millis(500), ws.next()).await
    {
        if text.contains("space_list") {
            found.push(text.to_string());
        }
    }
    found
}

#[tokio::test]
async fn an_account_keeps_no_list_until_it_starts_one() {
    let rig = rig().await;
    let alice = rig.alice().await;
    let nothing = json!({ "sealed": null, "revision": null });
    assert_eq!(rig.sealed(&alice).await, nothing);

    let (status, body) = rig.put(&alice, start(b"locked")).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let (status, state) = rig.call("GET", PATH, &alice, None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(state, json!({ "revision": body["revision"] }));
    let kept = rig.sealed(&alice).await;
    assert_eq!(kept["sealed"], BASE64.encode(b"locked"));
    assert_eq!(kept["revision"], body["revision"]);

    let bob = support::app::register_token(&rig.store, "bob").await;
    assert_eq!(
        rig.sealed(&bob).await,
        nothing,
        "somebody else's is not there"
    );
}

#[tokio::test]
async fn starting_a_list_takes_the_right_password() {
    let rig = rig().await;
    let alice = rig.alice().await;
    let sealed = BASE64.encode(b"locked");
    let proof = BASE64.encode(PROOF);
    let (status, _) = rig
        .put(&alice, json!({ "sealed": sealed, "proof": proof }))
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, _) = rig
        .put(
            &alice,
            json!({ "sealed": sealed, "proof": proof, "password": "not it at all" }),
        )
        .await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(rig.sealed(&alice).await["sealed"], Value::Null);

    let (_, kept) = rig.put(&alice, start(b"locked")).await;
    let over = json!({
        "sealed": sealed,
        "proof": proof,
        "replaces": kept["revision"],
        "password": "not it at all",
    });
    let (status, _) = rig.put(&alice, over).await;
    assert_eq!(
        status,
        StatusCode::FORBIDDEN,
        "started over with a typing mistake"
    );
}

/// A session alone, as whoever took one holds, does not get the bytes to guess the password with.
#[tokio::test]
async fn reading_it_back_takes_the_password_or_the_proof_of_the_key() {
    let rig = rig().await;
    let alice = rig.alice().await;
    rig.put(&alice, start(b"locked")).await;
    for (tried, expected) in [
        (json!({}), StatusCode::BAD_REQUEST),
        (
            json!({ "password": "not it at all" }),
            StatusCode::FORBIDDEN,
        ),
        (
            json!({ "proof": BASE64.encode([8; 32]) }),
            StatusCode::FORBIDDEN,
        ),
        (
            json!({ "proof": BASE64.encode([7; 5]) }),
            StatusCode::BAD_REQUEST,
        ),
        (json!({ "password": PASSWORD }), StatusCode::OK),
        (json!({ "proof": BASE64.encode(PROOF) }), StatusCode::OK),
    ] {
        let (status, body) = rig.call("POST", OPEN, &alice, Some(tried.clone())).await;
        assert_eq!(status, expected, "{tried}: {body}");
        let bytes = body["sealed"] == BASE64.encode(b"locked");
        assert_eq!(bytes, expected == StatusCode::OK, "{tried}: {body}");
    }
    let (_, state) = rig.call("GET", PATH, &alice, None).await;
    assert_eq!(state.as_object().unwrap().len(), 1, "{state}");
}

#[tokio::test]
async fn a_server_not_told_to_keep_lists_has_none_of_it() {
    let mut rig = rig().await;
    let alice = rig.alice().await;
    rig.state.space_lists = false;
    let proof = json!({ "proof": BASE64.encode(PROOF) });
    for (method, uri, body) in [
        ("GET", PATH, None),
        ("PUT", PATH, Some(start(b"locked"))),
        ("DELETE", PATH, None),
        ("POST", OPEN, Some(proof)),
    ] {
        let (status, _) = rig.call(method, uri, &alice, body).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{method} {uri}");
    }
}

#[tokio::test]
async fn only_the_newest_revision_can_be_replaced() {
    let rig = rig().await;
    let alice = rig.alice().await;
    let (_, first) = rig.put(&alice, start(b"one")).await;
    let (status, _) = rig.put(&alice, start(b"again")).await;
    assert_eq!(status, StatusCode::CONFLICT, "a second start");

    let next = |bytes: &[u8], from: &Value| json!({ "sealed": BASE64.encode(bytes), "proof": BASE64.encode(PROOF), "replaces": from });
    let (status, second) = rig.put(&alice, next(b"two", &first["revision"])).await;
    assert_eq!(status, StatusCode::OK);
    assert!(second["revision"].as_i64() > first["revision"].as_i64());
    let (status, _) = rig.put(&alice, next(b"late", &first["revision"])).await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(rig.sealed(&alice).await["sealed"], BASE64.encode(b"two"));

    let (status, _) = rig.call("DELETE", PATH, &alice, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);
    let (status, _) = rig.put(&alice, next(b"ghost", &second["revision"])).await;
    assert_eq!(status, StatusCode::CONFLICT, "a deleted list stays deleted");
    assert_eq!(rig.sealed(&alice).await["sealed"], Value::Null);
    let (status, _) = rig.call("DELETE", PATH, &alice, None).await;
    assert_eq!(status, StatusCode::NO_CONTENT, "and can be deleted twice");
}

#[tokio::test]
async fn a_list_of_an_unusable_size_is_refused() {
    let rig = rig().await;
    let alice = rig.alice().await;
    for size in [0, MAX_SPACE_LIST_BYTES + 1] {
        let (status, _) = rig.put(&alice, start(&vec![7; size])).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{size}");
    }
    let (status, _) = rig
        .put(
            &alice,
            json!({ "sealed": "not base64!", "proof": BASE64.encode(PROOF), "password": PASSWORD }),
        )
        .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    let (status, _) = rig.put(&alice, start(&vec![7; MAX_SPACE_LIST_BYTES])).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn the_other_devices_hear_of_a_change_and_nobody_else() {
    let rig = rig().await;
    let phone = rig.alice().await;
    let laptop = rig.sign_in("alice", "Laptop").await;
    let bob = support::app::register_token(&rig.store, "bob").await;
    let addr = serve(rig.state.clone()).await;
    let mut phone_ws = rig.socket(addr, &phone).await;
    let mut laptop_ws = rig.socket(addr, &laptop).await;
    let mut bob_ws = rig.socket(addr, &bob).await;

    rig.put(&phone, start(b"locked")).await;
    assert_eq!(
        told(&mut laptop_ws).await,
        [r#"{"type":"space_list.changed"}"#]
    );
    assert!(
        told(&mut phone_ws).await.is_empty(),
        "the device that did it"
    );
    assert!(told(&mut bob_ws).await.is_empty());

    rig.call("DELETE", PATH, &laptop, None).await;
    assert_eq!(told(&mut phone_ws).await.len(), 1);
}

#[tokio::test]
async fn it_goes_with_the_account() {
    let rig = rig().await;
    let alice = rig.alice().await;
    let id = rig
        .store
        .authenticate(&alice)
        .await
        .unwrap()
        .unwrap()
        .user_id;
    rig.put(&alice, start(b"locked")).await;
    assert!(rig.store.space_list(id).await.unwrap().is_some());
    let (status, body) = rig
        .call(
            "DELETE",
            "/account",
            &alice,
            Some(json!({ "password": PASSWORD })),
        )
        .await;
    assert_eq!(status, StatusCode::NO_CONTENT, "{body}");
    assert!(rig.store.space_list(id).await.unwrap().is_none());
}

#[tokio::test]
async fn the_members_own_export_says_when_it_changed_and_leaves_the_bytes_out() {
    let (store, _guard) = support::new_store("slimm-space-list-export").await;
    let w = world(store.clone());
    let (token, _) = account(&store, "alice").await;
    let id = store.authenticate(&token).await.unwrap().unwrap().user_id;
    store
        .put_space_list(
            id,
            NewSpaceList {
                sealed: b"locked",
                proof_hash: &PROOF,
            },
            None,
        )
        .await
        .unwrap()
        .unwrap();
    let list = w.archive(&token, "member").await.json("space_list.json");
    assert!(list["updated_at"].is_i64());
    assert_eq!(list.as_object().unwrap().len(), 1, "{list}");
}
