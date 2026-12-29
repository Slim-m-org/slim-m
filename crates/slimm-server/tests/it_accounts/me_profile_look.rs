// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The ring and the call tile on `/me` and on the profile others read.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_server::hub::{Event, Hub};
use tower::ServiceExt;

use crate::support;
use support::app::{json_body, request};

struct World {
    app: Router,
    hub: Hub,
    alice: (String, String),
    bob: String,
    _guard: support::TestDbGuard,
}

async fn register(app: &Router, username: &str, invite: Option<&str>) -> (String, String) {
    let mut body = json!({
        "username": username,
        "display_name": username,
        "password": "hunter2hunter2",
        "device_name": "cli"
    });
    if let Some(code) = invite {
        body["invite_code"] = json!(code);
    }
    let body = call(app, "POST", "/auth/register", None, Some(body))
        .await
        .1;
    (
        body["access_token"].as_str().unwrap().to_owned(),
        body["user_id"].as_str().unwrap().to_owned(),
    )
}

async fn call(
    app: &Router,
    method: &str,
    uri: &str,
    token: Option<&str>,
    body: Option<Value>,
) -> (StatusCode, Value) {
    let response = app
        .clone()
        .oneshot(request(method, uri, token, body))
        .await
        .unwrap();
    (response.status(), json_body(response).await)
}

async fn world(prefix: &str) -> World {
    let (store, guard) = support::new_store(prefix).await;
    let hub = Hub::new();
    let app = support::app::builder(store).hub(hub.clone()).router();
    let alice = register(&app, "alice", None).await;
    let invite = call(&app, "POST", "/invites", Some(&alice.0), Some(json!({}))).await;
    let code = invite.1["code"].as_str().unwrap().to_owned();
    let bob = register(&app, "bob", Some(&code)).await.0;
    World {
        app,
        hub,
        alice,
        bob,
        _guard: guard,
    }
}

impl World {
    async fn patch(&self, body: Value) -> StatusCode {
        call(&self.app, "PATCH", "/me", Some(&self.alice.0), Some(body))
            .await
            .0
    }

    /// Alice's look as she reads it herself and as bob reads it on every route that carries profiles.
    async fn looks(&self) -> Vec<Value> {
        let id = &self.alice.1;
        let me = call(&self.app, "GET", "/me", Some(&self.alice.0), None).await;
        let mut seen = vec![me.1];
        for uri in [
            format!("/users/{id}"),
            format!("/users?ids={id}"),
            "/members".to_owned(),
        ] {
            let (status, body) = call(&self.app, "GET", &uri, Some(&self.bob), None).await;
            assert_eq!(status, StatusCode::OK, "{uri}");
            seen.push(match body.as_array() {
                Some(list) => list.iter().find(|u| u["id"] == **id).unwrap().clone(),
                None => body,
            });
        }
        seen.iter()
            .map(|p| json!([p["profile_ring"], p["call_tile"], p["call_tile_rgb"]]))
            .collect()
    }
}

#[tokio::test]
async fn an_account_that_never_chose_has_the_ring_and_a_banner_tile() {
    let w = world("slimm-look-default").await;
    // A strong colour of one's own changes nothing about the default.
    w.patch(json!({ "profile_color_rgb": 0xFF_00_00 })).await;
    assert_eq!(w.looks().await, vec![json!([true, "banner", null]); 4]);
}

#[tokio::test]
async fn each_choice_is_kept_alone_and_seen_by_everybody() {
    let w = world("slimm-look-choose").await;
    for (patch, look) in [
        (
            json!({ "profile_ring": false }),
            json!([false, "banner", null]),
        ),
        (
            json!({ "call_tile": "color" }),
            json!([false, "color", null]),
        ),
        (
            json!({ "call_tile_rgb": 0x33_66_FF }),
            json!([false, "color", 0x33_66_FF]),
        ),
        (
            json!({ "call_tile": "plain" }),
            json!([false, "plain", 0x33_66_FF]),
        ),
        (
            json!({ "profile_color": 2, "profile_ring": true }),
            json!([true, "plain", 0x33_66_FF]),
        ),
    ] {
        assert_eq!(w.patch(patch.clone()).await, StatusCode::OK, "{patch}");
        assert_eq!(w.looks().await, vec![look; 4], "after {patch}");
    }
}

#[tokio::test]
async fn a_change_is_announced_and_the_same_again_is_not() {
    let w = world("slimm-look-event").await;
    // The first read of `/me` hands this unclaimed Space to alice and says so.
    w.looks().await;
    let mut events = w.hub.subscribe();
    let mut announced = async |patch: Value| {
        assert_eq!(w.patch(patch).await, StatusCode::OK);
        let mut count = 0;
        while let Ok(event) = events.try_recv() {
            count += usize::from(matches!(event, Event::ProfileChanged(_)));
        }
        count
    };
    for patch in [
        json!({ "profile_ring": false }),
        json!({ "call_tile": "plain" }),
        json!({ "call_tile_rgb": 1 }),
    ] {
        assert_eq!(announced(patch.clone()).await, 1, "{patch}");
        assert_eq!(announced(patch.clone()).await, 0, "{patch} again");
    }
}

#[tokio::test]
async fn a_word_or_a_colour_that_does_not_exist_is_refused() {
    let w = world("slimm-look-refused").await;
    for bad in [
        json!({ "call_tile": "sparkles" }),
        json!({ "call_tile": "" }),
        json!({ "call_tile_rgb": -1 }),
        json!({ "call_tile_rgb": 0x1_00_00_00 }),
        json!({}),
    ] {
        assert_eq!(w.patch(bad.clone()).await, StatusCode::BAD_REQUEST, "{bad}");
    }
    assert_eq!(w.looks().await, vec![json!([true, "banner", null]); 4]);
}
