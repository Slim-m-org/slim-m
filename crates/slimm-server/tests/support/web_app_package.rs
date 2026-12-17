// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Package files and the Dock's package routes, for the tests of a module's web app (decision 0149).

use axum::body::Body;
use axum::http::{Request, StatusCode};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use serde_json::{Value, json};
use slimm_server::permissions::Permissions;
use tower::ServiceExt;

use super::module_world::World;
use super::wasm_fixtures::{canned_ok_wasm, sha256_hex};

pub const OTHER_PAGE: &[u8] = b"<!doctype html><title>arena 2</title>";

pub fn manifest(wasm: &[u8], page: &[u8]) -> Value {
    json!({
        "schema": 1,
        "id": "arena",
        "name": "Arena",
        "version": "0.1.0",
        "summary": "a low poly arena",
        "artifact": {"kind": "wasm", "path": "module.wasm", "sha256": sha256_hex(wasm)},
        "runtime": {"backend": "wasm"},
        "addon_api": 8,
        "capabilities": ["web.app"],
        "permissions": [{"key": "play", "name": "Play", "description": "play it"}],
        "web_app": {
            "title": "Low Poly Arena",
            "permission": "play",
            "max_players": 12,
            "artifact": {"path": "modules/arena/0.1.0/app.html", "sha256": sha256_hex(page)}
        }
    })
}

pub fn package(manifest: Value, wasm: &[u8], page: Option<&[u8]>) -> Value {
    let mut package = json!({"$slim": "module-package/1", "manifest": manifest, "artifact": STANDARD.encode(wasm)});
    if let Some(page) = page {
        package["web_artifact"] = json!(STANDARD.encode(page));
    }
    package
}

pub fn good(page: &[u8]) -> Value {
    let wasm = canned_ok_wasm("hello");
    package(manifest(&wasm, page), &wasm, Some(page))
}

pub async fn admin(w: &World) -> String {
    let role = w
        .store
        .create_role("admin", Permissions::ADMINISTRATOR, false)
        .await
        .unwrap();
    let admin = w.store.create_user("root", "Root").await.unwrap();
    w.store.assign_role(admin.id, role).await.unwrap();
    w.store
        .open_session(admin.id, "laptop")
        .await
        .unwrap()
        .access_token
}

pub async fn call(
    w: &World,
    method: &str,
    uri: &str,
    token: &str,
    body: Option<Value>,
) -> (StatusCode, Value) {
    let request = Request::builder()
        .method(method)
        .uri(uri)
        .header("authorization", format!("Bearer {token}"))
        .header("content-type", "application/json")
        .body(body.map_or_else(Body::empty, |b| Body::from(b.to_string())))
        .unwrap();
    let response = w.router.clone().oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
        .await
        .unwrap();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

pub async fn install(
    w: &World,
    token: &str,
    package: Value,
    approved: Option<&[&str]>,
) -> (StatusCode, Value) {
    let mut body = json!({"package": package, "version": "0.1.0"});
    if let Some(approved) = approved {
        body["approved_host_capabilities"] = json!(approved);
    }
    call(w, "POST", "/space/dock/packages/install", token, Some(body)).await
}

pub async fn preview(w: &World, token: &str, package: Value) -> (StatusCode, Value) {
    call(
        w,
        "POST",
        "/space/dock/packages/preview",
        token,
        Some(package),
    )
    .await
}
