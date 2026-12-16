// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Every source a module comes from carries its web app (decision 0149): a registry, the
//! operator's `dev` directory, and a registry that serves the wrong page.

use axum::Router;
use axum::body::Body;
use axum::http::{Request, StatusCode};
use axum::routing::get;
use serde_json::{Value, json};
use slimm_server::config::Config;
use slimm_server::db;
use slimm_server::http::dock::Dock;
use slimm_server::permissions::Permissions;
use slimm_server::store::Store;
use tokio::net::TcpListener;
use tower::ServiceExt;

use crate::support;
use support::wasm_fixtures::{canned_ok_wasm, sha256_hex};

const PAGE: &[u8] = b"<!doctype html><title>from a source</title>";
const INDEX: &str = r#"{"schema":1,"modules":[{"id":"arena","name":"Arena","version":"0.1.0","summary":"a low poly arena"}]}"#;

fn manifest(wasm: &[u8], page: &[u8]) -> Value {
    json!({
        "schema": 1, "id": "arena", "name": "Arena", "version": "0.1.0",
        "summary": "a low poly arena",
        "artifact": {"kind": "wasm", "path": "modules/arena/0.1.0/module.wasm", "sha256": sha256_hex(wasm)},
        "runtime": {"backend": "wasm"},
        "addon_api": 8,
        "capabilities": ["web.app"],
        "web_app": {"title": "Arena", "artifact": {"path": "modules/arena/0.1.0/app.html", "sha256": sha256_hex(page)}}
    })
}

async fn registry(manifest: Value, wasm: Vec<u8>, page: Vec<u8>) -> String {
    let router = Router::new()
        .route(
            "/index.json",
            get(|| async { axum::Json(serde_json::from_str::<Value>(INDEX).unwrap()) }),
        )
        .route(
            "/modules/arena/manifest.json",
            get(move || {
                let m = manifest.clone();
                async move { axum::Json(m) }
            }),
        )
        .route(
            "/modules/arena/0.1.0/module.wasm",
            get(move || {
                let w = wasm.clone();
                async move { w }
            }),
        )
        .route(
            "/modules/arena/0.1.0/app.html",
            get(move || {
                let p = page.clone();
                async move { p }
            }),
        );
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}/", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    base
}

struct Rig {
    router: Router,
    token: String,
    store: Store,
    _guard: support::TestDbGuard,
}

async fn rig(name: &str, dock: Dock) -> Rig {
    let (path, guard) = support::TestDbGuard::new(name);
    let config = Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..Config::default()
    };
    let store = Store::new(db::connect(&config).await.unwrap());
    store
        .create_role("everyone", Permissions::VIEW_CHANNEL, true)
        .await
        .unwrap();
    let role = store
        .create_role("admin", Permissions::ADMINISTRATOR, false)
        .await
        .unwrap();
    let admin = store.create_user("root", "Root").await.unwrap();
    store.assign_role(admin.id, role).await.unwrap();
    let token = store
        .open_session(admin.id, "laptop")
        .await
        .unwrap()
        .access_token;
    let router = support::app::builder(store.clone()).dock(dock).router();
    Rig {
        router,
        token,
        store,
        _guard: guard,
    }
}

impl Rig {
    async fn install(&self, uri: &str) -> (StatusCode, Value) {
        let request = Request::builder()
            .method("POST")
            .uri(uri)
            .header("authorization", format!("Bearer {}", self.token))
            .header("content-type", "application/json")
            .body(Body::from(
                json!({"version": "0.1.0", "approved_host_capabilities": ["web.app"]}).to_string(),
            ))
            .unwrap();
        let response = self.router.clone().oneshot(request).await.unwrap();
        let status = response.status();
        let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .unwrap();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }
}

#[tokio::test]
async fn a_registry_install_fetches_and_stores_the_page() {
    let wasm = canned_ok_wasm("hello");
    let base = registry(manifest(&wasm, PAGE), wasm, PAGE.to_vec()).await;
    let r = rig("slimm-wa-src-registry", Dock::for_test(&base)).await;
    let (status, installed) = r.install("/space/dock/modules/arena/install").await;
    assert_eq!(status, StatusCode::OK, "{installed}");
    let app = r.store.module_web_app("arena").await.unwrap().unwrap();
    assert_eq!(
        r.store
            .module_web_page("arena", &app.sha256)
            .await
            .unwrap()
            .as_deref(),
        Some(PAGE)
    );
}

#[tokio::test]
async fn a_registry_that_serves_another_page_installs_nothing() {
    let wasm = canned_ok_wasm("hello");
    let base = registry(manifest(&wasm, PAGE), wasm, b"<p>swapped</p>".to_vec()).await;
    let r = rig("slimm-wa-src-swapped", Dock::for_test(&base)).await;
    let (status, body) = r.install("/space/dock/modules/arena/install").await;
    assert_eq!(status, StatusCode::BAD_GATEWAY, "{body}");
    assert!(r.store.installed_module("arena").await.unwrap().is_none());
}

#[tokio::test]
async fn the_dev_directory_carries_the_page_too() {
    let (dir, _dir_guard) = support::TestDirGuard::new("slimm-wa-src-dev");
    std::fs::create_dir_all(&dir).unwrap();
    let wasm = canned_ok_wasm("hello");
    let module = dir.join("modules/arena");
    std::fs::create_dir_all(module.join("0.1.0")).unwrap();
    std::fs::write(
        module.join("manifest.json"),
        manifest(&wasm, PAGE).to_string(),
    )
    .unwrap();
    std::fs::write(module.join("0.1.0/module.wasm"), &wasm).unwrap();
    std::fs::write(module.join("0.1.0/app.html"), PAGE).unwrap();
    std::fs::write(dir.join("index.json"), INDEX).unwrap();
    let r = rig(
        "slimm-wa-src-dev",
        Dock::for_test_with_dev("http://127.0.0.1:9/", &dir),
    )
    .await;
    let (status, installed) = r
        .install("/space/dock/modules/arena/install?source=dev")
        .await;
    assert_eq!(status, StatusCode::OK, "{installed}");
    let app = r.store.module_web_app("arena").await.unwrap().unwrap();
    assert_eq!(
        r.store
            .module_web_page("arena", &app.sha256)
            .await
            .unwrap()
            .as_deref(),
        Some(PAGE)
    );
}
