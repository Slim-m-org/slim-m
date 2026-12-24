// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The admin's limit on custom emoji: it refuses new ones and touches nothing that exists.

use axum::Router;
use axum::http::StatusCode;
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};
use slimm_server::ids::EmojiId;
use slimm_server::store::Store;
use tower::ServiceExt;

use crate::support;
use support::app::{app, json_body, register_token, request};

struct World {
    store: Store,
    app: Router,
    admin: String,
    _guard: support::TestDbGuard,
}

async fn world() -> World {
    let (store, guard) = support::new_store("slimm-emoji-limit").await;
    let app = app(store.clone());
    let admin = register_token(&store, "admin").await;
    World {
        store,
        app,
        admin,
        _guard: guard,
    }
}

/// Rows sharing one picture, put there as they were before any limit was set.
async fn seed(store: &Store, count: usize) -> Vec<EmojiId> {
    let sha = [7u8; 32];
    store
        .store_attachment(&sha, 1, "image/png", "seed.img", None)
        .await
        .unwrap();
    let mut ids = Vec::new();
    for n in 0..count {
        let id = EmojiId::generate();
        let name = format!("seed_{n}");
        let added = store.create_custom_emoji(id, &name, &sha, None).await;
        added.unwrap().unwrap();
        ids.push(id);
    }
    ids
}

impl World {
    async fn call(&self, method: &str, uri: &str, body: Option<Value>) -> (StatusCode, Value) {
        let asked = request(method, uri, Some(&self.admin), body);
        let answer = self.app.clone().oneshot(asked).await.unwrap();
        let status = answer.status();
        let body = match status {
            StatusCode::NO_CONTENT => Value::Null,
            _ => json_body(answer).await,
        };
        (status, body)
    }

    async fn limit(&self, limit: i64) {
        let body = Some(json!({"limit": limit}));
        let (status, _) = self.call("PATCH", "/space/emoji-limit", body).await;
        assert_eq!(status, StatusCode::OK);
    }

    async fn add(&self, name: &str) -> (StatusCode, Value) {
        let uri = format!("/emoji?name={name}");
        let mut asked = request("POST", &uri, Some(&self.admin), None);
        *asked.body_mut() = support::images::small_png().into();
        let answer = self.app.clone().oneshot(asked).await.unwrap();
        (answer.status(), json_body(answer).await)
    }

    async fn count(&self) -> usize {
        self.store.list_custom_emoji().await.unwrap().len()
    }
}

#[tokio::test]
async fn a_limit_below_the_count_deletes_nothing_and_only_refuses_more() {
    let world = world().await;
    let ids = seed(&world.store, 502).await;
    world.limit(500).await;
    assert_eq!(world.count().await, 502);

    let (status, body) = world.add("one_more").await;
    assert_eq!(status, StatusCode::CONFLICT);
    assert_eq!(body["code"], "full");

    let rename = format!("/emoji/{}", ids[0]);
    let (status, _) = world
        .call("PATCH", &rename, Some(json!({"name": "renamed"})))
        .await;
    assert_eq!(status, StatusCode::OK);

    for id in &ids[..2] {
        world.call("DELETE", &format!("/emoji/{id}"), None).await;
    }
    assert_eq!(world.count().await, 500);
    assert_eq!(world.add("one_more").await.0, StatusCode::CONFLICT);

    world
        .call("DELETE", &format!("/emoji/{}", ids[2]), None)
        .await;
    assert_eq!(world.add("one_more").await.0, StatusCode::CREATED);
    assert_eq!(world.count().await, 500);
}

#[tokio::test]
async fn zero_is_no_limit_and_the_default() {
    let world = world().await;
    let (_, body) = world.call("GET", "/space/emoji-limit", None).await;
    assert_eq!(body["limit"], 0);

    seed(&world.store, 2).await;
    world.limit(1).await;
    assert_eq!(world.add("refused").await.0, StatusCode::CONFLICT);
    world.limit(0).await;
    assert_eq!(world.add("taken").await.0, StatusCode::CREATED);
}

#[tokio::test(flavor = "multi_thread")]
async fn two_at_once_cannot_both_take_the_last_place() {
    let world = world().await;
    seed(&world.store, 3).await;
    world.limit(4).await;
    let sha = [7u8; 32];

    let add = |name: &'static str| {
        let store = world.store.clone();
        tokio::spawn(async move {
            let id = EmojiId::generate();
            store
                .create_custom_emoji(id, name, &sha, None)
                .await
                .unwrap()
        })
    };
    let (a, b) = tokio::join!(add("first"), add("second"));
    let taken = [a.unwrap(), b.unwrap()]
        .iter()
        .filter(|r| r.is_ok())
        .count();

    assert_eq!(taken, 1);
    assert_eq!(world.count().await, 4);
}

#[tokio::test]
async fn a_bulk_upload_adds_what_fits_and_answers_with_only_those() {
    let world = world().await;
    seed(&world.store, 1).await;
    world.limit(3).await;
    let image = STANDARD.encode(support::images::small_png());
    let batch = |names: &[&str]| {
        let images: Vec<_> = names
            .iter()
            .map(|name| json!({"name": name, "data": image}))
            .collect();
        Some(json!({ "images": images }))
    };

    let asked = batch(&["one_aa", "two_bb", "three_cc", "four_dd"]);
    let (status, body) = world.call("POST", "/emoji/bulk", asked).await;
    assert_eq!(status, StatusCode::CREATED, "{body}");
    let added: Vec<_> = body
        .as_array()
        .unwrap()
        .iter()
        .map(|e| &e["name"])
        .collect();
    assert_eq!(added, [&json!("one_aa"), &json!("two_bb")]);

    let (status, body) = world.call("POST", "/emoji/bulk", batch(&["five_ee"])).await;
    assert_eq!((status, body), (StatusCode::CREATED, json!([])));
    assert_eq!(world.count().await, 3);
}

#[tokio::test]
async fn only_a_manager_sets_it_and_the_log_keeps_the_old_and_new_value() {
    let world = world().await;
    let member = register_token(&world.store, "member").await;
    let body = Some(json!({"limit": 5}));
    let asked = request("PATCH", "/space/emoji-limit", Some(&member), body);
    let refused = world.app.clone().oneshot(asked).await.unwrap();
    assert_eq!(refused.status(), StatusCode::FORBIDDEN);
    let negative = Some(json!({"limit": -1}));
    let (status, _) = world.call("PATCH", "/space/emoji-limit", negative).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);

    world.limit(500).await;
    world.limit(500).await;
    world.limit(0).await;

    let rows = world.store.admin_changes(None, 50).await.unwrap();
    let details: Vec<Value> = rows
        .iter()
        .filter(|row| row.action == "space.emoji_limit")
        .map(|row| serde_json::from_str(&row.detail).unwrap())
        .collect();
    assert_eq!(
        details,
        [json!({"from": 500, "to": 0}), json!({"from": 0, "to": 500})]
    );
}
