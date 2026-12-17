// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A deployment with a module that ships a web app (decision 0149), members with sessions, and
//! the page's socket on a real listener.

use std::net::SocketAddr;
use std::time::Duration;

use axum::body::Body;
use axum::http::Request;
use futures_util::{SinkExt, StreamExt};
use serde_json::{Value, json};
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::store::{
    DockProvenance, InstallModuleRequest, ModuleExtensionPointSpec, ModulePermissionSpec,
    ModulePlatform, ModuleRuntimeLimits, WebPage,
};
use tokio_tungstenite::connect_async;
use tokio_tungstenite::tungstenite::Message as WsMessage;
use tower::ServiceExt;

use super::module_world::{World, world};
use super::wasm_fixtures::{canned_ok_wasm, sha256_hex};
use super::ws::{Client, FRAME_TIMEOUT, serve};

pub const PAGE: &[u8] = b"<!doctype html><title>arena</title><p>low poly</p>";

pub struct Member {
    pub user: UserId,
    pub token: String,
}

pub struct Arena {
    pub w: World,
    pub channel: ChannelId,
    pub addr: SocketAddr,
}

/// Installs `id` as an approved, enabled module with a web app; `permission` is the module permission it asks for, and an id starting with `private` asks for no shared data.
pub async fn install_app(w: &World, id: &str, max_players: u32, permission: Option<&str>) {
    install_app_with(w, id, max_players, permission, &[]).await;
}

/// [`install_app`] with extension points, so the module can also be launched as an app.
pub async fn install_app_with(
    w: &World,
    id: &str,
    max_players: u32,
    permission: Option<&str>,
    extension_points: &[ModuleExtensionPointSpec<'_>],
) {
    let wasm = canned_ok_wasm("hello");
    let sha = sha256_hex(PAGE);
    let host = ["web.app".to_owned()];
    let permissions = [ModulePermissionSpec {
        key: "play",
        name: "Play",
        description: "play it",
    }];
    let platform = ModulePlatform {
        addon_api: 8,
        ..ModulePlatform::default()
    };
    w.store
        .install_module_from_dock(
            InstallModuleRequest {
                id,
                name: "Arena",
                version: "0.1.0",
                artifact_sha256: &sha256_hex(&wasm),
                approved_capabilities: &host,
                runtime_limits: &ModuleRuntimeLimits::default(),
                permissions: &permissions,
                extension_points,
            },
            &wasm,
            &DockProvenance {
                manifest_json: None,
                host_capabilities: &host,
                source_repo: None,
                network_hosts: &[],
                local_network_approved: false,
                schedules: &[],
                platform: &platform,
                web_page: Some(WebPage {
                    title: "Low Poly Arena",
                    permission,
                    max_players,
                    shared_data: !id.starts_with("private"),
                    sha256: &sha,
                    bytes: PAGE,
                }),
            },
        )
        .await
        .unwrap();
    w.store.set_module_enabled(id, true).await.unwrap();
}

/// A deployment with the module `arena` (anyone may play) and a text channel.
pub async fn arena(name: &str, max_players: u32) -> Arena {
    let w = world(name).await;
    install_app(&w, "arena", max_players, None).await;
    let channel = w.store.create_channel("lounge", "text").await.unwrap().id;
    let addr = serve(w.state.clone()).await;
    Arena { w, channel, addr }
}

impl Arena {
    pub async fn member(&self, name: &str) -> Member {
        let user = self.w.store.create_user(name, name).await.unwrap();
        let token = self
            .w
            .store
            .open_session(user.id, "device")
            .await
            .unwrap()
            .access_token;
        Member {
            user: user.id,
            token,
        }
    }

    /// The route's answer to a request to play `module` as `token`.
    pub async fn session(&self, token: &str, module: &str) -> (u16, Value) {
        let request = Request::builder()
            .method("POST")
            .uri(format!(
                "/channels/{}/web-apps/{module}/sessions",
                self.channel
            ))
            .header("authorization", format!("Bearer {token}"))
            .body(Body::empty())
            .unwrap();
        let response = self.w.router.clone().oneshot(request).await.unwrap();
        let status = response.status().as_u16();
        let bytes = axum::body::to_bytes(response.into_body(), usize::MAX)
            .await
            .unwrap();
        (
            status,
            serde_json::from_slice(&bytes).unwrap_or(Value::Null),
        )
    }

    pub async fn ticket(&self, member: &Member, module: &str) -> String {
        let (status, body) = self.session(&member.token, module).await;
        assert_eq!(status, 200, "{body}");
        body["ticket"].as_str().unwrap().to_owned()
    }

    /// Opens the socket and says hello with `hello`, without reading anything back.
    pub async fn open_with(&self, hello: Value) -> Client {
        let (mut ws, _) = connect_async(format!("ws://{}/web-apps/socket", self.addr))
            .await
            .unwrap();
        ws.send(WsMessage::Text(hello.to_string())).await.unwrap();
        ws
    }

    /// A member's ticket, used at once; the connection and its `welcome`.
    pub async fn join(&self, member: &Member) -> (Client, Value) {
        self.join_module(member, "arena").await
    }

    pub async fn join_module(&self, member: &Member, module: &str) -> (Client, Value) {
        let ticket = self.ticket(member, module).await;
        let mut ws = self
            .open_with(json!({"t": "hello", "v": 1, "ticket": ticket}))
            .await;
        let welcome = next(&mut ws).await;
        assert_eq!(welcome["t"], "welcome", "{welcome}");
        (ws, welcome)
    }
}

/// The next frame, failing the test when none comes.
pub async fn next(ws: &mut Client) -> Value {
    super::ws::read_frame_within(ws, FRAME_TIMEOUT).await
}

pub async fn send(ws: &mut Client, frame: Value) {
    ws.send(WsMessage::Text(frame.to_string())).await.unwrap();
}

/// Fails the test when anything arrives within a short window.
pub async fn quiet(ws: &mut Client) {
    let heard = tokio::time::timeout(Duration::from_millis(300), ws.next()).await;
    assert!(heard.is_err(), "unexpected frame: {heard:?}");
}

/// Reads until the connection ends; the `bye` reason it carried, if it said one.
pub async fn ended(ws: &mut Client) -> Option<String> {
    let mut reason = None;
    let drained = tokio::time::timeout(FRAME_TIMEOUT, async {
        while let Some(Ok(frame)) = ws.next().await {
            if let WsMessage::Text(text) = frame {
                let value: Value = serde_json::from_str(&text).unwrap();
                if value["t"] == "bye" {
                    reason = value["reason"].as_str().map(str::to_owned);
                }
            }
        }
    })
    .await;
    assert!(drained.is_ok(), "the connection never ended");
    reason
}

/// Drops the connection without a close frame, as a vanished network does.
pub fn vanish(ws: Client) {
    drop(ws);
}
