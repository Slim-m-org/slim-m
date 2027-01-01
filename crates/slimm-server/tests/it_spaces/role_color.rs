// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `Role.color` over `PATCH /roles/{roleId}`: a palette index a role manager
//! sets or clears with null, carried on every role read, and refused outside the palette. With it
//! `Role.color_rgb`, any colour at all, beside which the index is the nearest one.

use axum::Router;
use axum::http::StatusCode;
use serde_json::{Value, json};
use tower::ServiceExt;

use crate::support;
use support::overwrite_harness::{app, new_store, register, request};

struct World {
    router: Router,
    admin: String,
    member: String,
    role_id: String,
    _guard: support::TestDbGuard,
}

async fn world() -> World {
    let (store, guard) = new_store("slimm-role-color").await;
    let (admin, _) = register(&store, "root").await;
    let (member, _) = register(&store, "nia").await;
    let router = app(store);
    let created = call(
        &router,
        "POST",
        "/roles",
        &admin,
        json!({"name": "mods", "permissions": 0}),
    )
    .await;
    assert_eq!(created.0, StatusCode::OK, "{}", created.1);
    World {
        role_id: created.1["id"].as_str().unwrap().to_owned(),
        router,
        admin,
        member,
        _guard: guard,
    }
}

async fn call(
    router: &Router,
    method: &str,
    uri: &str,
    token: &str,
    body: Value,
) -> (StatusCode, Value) {
    let body = (method != "GET").then_some(body);
    let response = router
        .clone()
        .oneshot(request(method, uri, Some(token), body))
        .await
        .unwrap();
    let status = response.status();
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

impl World {
    async fn set_color(&self, token: &str, color: Value) -> (StatusCode, Value) {
        let uri = format!("/roles/{}", self.role_id);
        call(&self.router, "PATCH", &uri, token, json!({"color": color})).await
    }

    async fn listed(&self) -> Value {
        let (_, roles) = call(&self.router, "GET", "/roles", &self.admin, Value::Null).await;
        let mut roles = roles.as_array().unwrap().iter();
        let ours = roles.find(|role| role["id"] == self.role_id.as_str());
        ours.unwrap().clone()
    }

    async fn listed_color(&self) -> Value {
        self.listed().await["color"].clone()
    }

    async fn patched(&self, body: Value) -> (StatusCode, Value) {
        let uri = format!("/roles/{}", self.role_id);
        call(&self.router, "PATCH", &uri, &self.admin, body).await
    }

    /// The nearest index and the exact colour, once `body` was sent.
    async fn looks_after(&self, body: Value) -> (Value, Value) {
        let (status, answer) = self.patched(body.clone()).await;
        assert_eq!(status, StatusCode::OK, "{body}: {answer}");
        let listed = self.listed().await;
        for field in ["color", "color_rgb"] {
            assert_eq!(answer[field], listed[field], "{field} after {body}");
        }
        (listed["color"].clone(), listed["color_rgb"].clone())
    }
}

#[tokio::test]
async fn a_new_role_has_no_colour_until_one_is_set() {
    let w = world().await;
    assert_eq!(w.listed_color().await, Value::Null);

    let (status, body) = w.set_color(&w.admin, json!(7)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["color"], 7);
    assert_eq!(w.listed_color().await, 7);
}

#[tokio::test]
async fn setting_the_colour_leaves_the_other_fields_alone() {
    let w = world().await;
    let uri = format!("/roles/{}", w.role_id);
    call(
        &w.router,
        "PATCH",
        &uri,
        &w.admin,
        json!({"hoist": true, "mentionable": true}),
    )
    .await;
    let (_, body) = w.set_color(&w.admin, json!(2)).await;
    assert_eq!(body["hoist"], true);
    assert_eq!(body["mentionable"], true);
    assert_eq!(body["name"], "mods");
}

#[tokio::test]
async fn a_colour_outside_the_palette_is_refused() {
    let w = world().await;
    for bad in [json!(-1), json!(11), json!(1_000_000)] {
        let (status, _) = w.set_color(&w.admin, bad.clone()).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{bad}");
    }
    let (status, _) = w.set_color(&w.admin, json!(10)).await;
    assert_eq!(status, StatusCode::OK);
}

#[tokio::test]
async fn only_a_role_manager_sets_a_colour() {
    let w = world().await;
    let (status, _) = w.set_color(&w.member, json!(3)).await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(w.listed_color().await, Value::Null);
}

#[tokio::test]
async fn null_clears_the_colour_and_leaving_it_out_keeps_it() {
    let w = world().await;
    w.set_color(&w.admin, json!(3)).await;
    let uri = format!("/roles/{}", w.role_id);
    let (status, _) = call(&w.router, "PATCH", &uri, &w.admin, json!({"hoist": true})).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(w.listed_color().await, 3);

    let (status, body) = w.set_color(&w.admin, Value::Null).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["color"], Value::Null);
    assert_eq!(w.listed_color().await, Value::Null);
}

#[tokio::test]
async fn any_colour_is_kept_exactly_beside_the_nearest_index() {
    let w = world().await;
    assert!(
        w.listed()
            .await
            .as_object()
            .unwrap()
            .contains_key("color_rgb")
    );
    for (exact, nearest) in [
        (0xFF_0000, 6),
        (0xFE_0000, 6),
        (0xFF_FFFF, 10),
        (0x00_0000, 10),
        (0x58_B4_D8, 1),
    ] {
        let looks = w.looks_after(json!({ "color_rgb": exact })).await;
        assert_eq!(looks, (json!(nearest), json!(exact)));
    }
    // The nearest index is the server's to say.
    let looks = w.looks_after(json!({"color": 3, "color_rgb": 0xFF_0000}));
    assert_eq!(looks.await, (json!(6), json!(0xFF_0000)));
}

#[tokio::test]
async fn an_older_app_that_sets_an_index_or_none_takes_the_exact_colour_away() {
    let w = world().await;
    for index in [json!(3), json!(6), json!(10), Value::Null] {
        w.looks_after(json!({"color_rgb": 0xFF_0000})).await;
        let looks = w.looks_after(json!({ "color": index })).await;
        assert_eq!(looks, (index, Value::Null));
    }
}

#[tokio::test]
async fn an_exact_colour_stays_when_something_else_changes() {
    let w = world().await;
    w.looks_after(json!({"color_rgb": 0x12_34_56})).await;
    let looks = w.looks_after(json!({"name": "crew", "hoist": true})).await;
    assert_eq!(looks.1, 0x12_34_56);
    let looks = w.looks_after(json!({"hoist": false, "color_rgb": null}));
    assert_eq!(looks.await.1, 0x12_34_56, "null says nothing");
}

#[tokio::test]
async fn what_is_no_colour_is_refused() {
    let w = world().await;
    for bad in [json!(-1), json!(0x0100_0000), json!("#ff0000"), json!(1.5)] {
        let (status, _) = w.patched(json!({ "color_rgb": bad })).await;
        assert!(status.is_client_error(), "{bad}: {status}");
    }
    let (status, _) = w.patched(json!({"color_rgb": null})).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "nothing to change");
    let listed = w.listed().await;
    assert!(listed["color"].is_null() && listed["color_rgb"].is_null());
}
