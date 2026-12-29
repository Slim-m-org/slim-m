// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A module that hears a call and is updated meanwhile: whoever is in the call agreed to the
//! words of the old one.

use std::time::Duration;

use axum::Router;
use axum::http::StatusCode;
use axum::routing::get;
use serde_json::{Value, json};
use slimm_server::http::dock::Dock;
use tokio::net::TcpListener;

use crate::support;
use support::app::call_as;
use support::call_audio_world::{MODULE, PURPOSE, Rig};
use support::wasm_fixtures::{canned_ok_wasm, sha256_hex};

const NEW_KEEPS: &str = "The transcript text, for good, and it is sent to our wiki.";
/// Longer than the server takes to look again at who may hear a call.
const LOOKS_AGAIN: Duration = Duration::from_secs(12);

/// Serves the module's next version, which keeps what it hears for good.
async fn registry() -> String {
    let wasm = canned_ok_wasm("new");
    let manifest = json!({
        "schema": 1, "id": MODULE, "name": "Hearer", "version": "0.2.0", "summary": "hears calls",
        "artifact": {"kind": "wasm", "path": "modules/hearer/module.wasm", "sha256": sha256_hex(&wasm)},
        "runtime": {"backend": "wasm"},
        "capabilities": ["call.audio", "kv.store"],
        "addon_api": 4,
        "call_audio": {"purpose": PURPOSE, "keeps": NEW_KEEPS},
    });
    let index = json!({"schema": 1, "modules": [
        {"id": MODULE, "name": "Hearer", "version": "0.2.0", "summary": "hears calls"}]});
    let router = Router::new()
        .route("/index.json", get(|| async { axum::Json(index) }))
        .route(
            "/modules/hearer/manifest.json",
            get(|| async { axum::Json(manifest) }),
        )
        .route("/modules/hearer/module.wasm", get(|| async { wasm }));
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}/", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
    base
}

/// Two people whose call the module hears, because both said yes.
async fn heard_call(name: &str) -> Rig {
    let rig = Rig::start(name, 2).await;
    let (a, b) = (&rig.people[0], &rig.people[1]);
    rig.join(a).await;
    rig.join(b).await;
    rig.ask(a).await;
    rig.answer(b, true).await;
    rig.wait_session(Some("on")).await;
    rig
}

/// What the people in the call are shown once the server had the time to look again.
async fn session_later(rig: &Rig) -> Value {
    let end = tokio::time::Instant::now() + LOOKS_AGAIN;
    loop {
        let session = rig.status(&rig.people[0]).await["session"].clone();
        if session.is_null() || tokio::time::Instant::now() > end {
            return session;
        }
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
}

#[tokio::test]
async fn an_update_ends_what_the_old_version_was_allowed_to_hear() {
    let rig = heard_call("call-audio-update").await;
    let mut state = rig.state.clone();
    state.dock = Dock::for_test(&registry().await);
    let router = slimm_server::http::router(state);
    let install =
        json!({"version": "0.2.0", "approved_host_capabilities": ["call.audio", "kv.store"]});
    let path = format!("/space/dock/modules/{MODULE}/install");
    let (status, installed) =
        call_as(&router, "POST", &path, &rig.admin.token, Some(install)).await;
    assert_eq!(status, StatusCode::OK, "{installed}");
    assert_eq!(installed["version"], "0.2.0");

    let session = session_later(&rig).await;
    assert!(
        session.is_null(),
        "nobody agreed to {NEW_KEEPS:?}, and the call is still heard: {session}"
    );
}

#[tokio::test]
async fn switching_the_module_off_ends_it() {
    let rig = heard_call("call-audio-off").await;
    let path = format!("/space/dock/modules/{MODULE}/disable");
    let (status, _) = rig.call(&rig.admin, "POST", &path, None).await;
    assert_eq!(status, StatusCode::OK);
    assert!(session_later(&rig).await.is_null());
}
