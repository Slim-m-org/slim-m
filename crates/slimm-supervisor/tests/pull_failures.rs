// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An allowed connector whose image cannot be downloaded: the server asks again only after
//! `runtime_unavailable`, never after `policy` (decision 0134).

mod support;

use axum::Router;
use axum::http::{Method, StatusCode, Uri};
use axum::response::{IntoResponse, Response};
use serde_json::{Value, json};
use slimm_supervisor::sandbox::isolated_network;
use support::{Client, TestDir, config, fixture, start};

const PATH: &str = "/v1/connectors/0196f2a0-0000-7000-8000-000000000001/create";

/// A runtime in order that has none of the connectors' images, and whose image store says `said`.
fn runtime(dir: &TestDir, said: (StatusCode, &'static str)) -> String {
    let socket = dir.0.join("runtime.sock");
    let listener = tokio::net::UnixListener::bind(&socket).unwrap();
    let app = Router::new().fallback(move |method: Method, uri: Uri| async move {
        let path = uri.path();
        if path == "/images/create" {
            return (said.0, axum::Json(json!({ "message": said.1 }))).into_response();
        }
        if path.starts_with("/images/ghcr.io") || method == Method::DELETE {
            return StatusCode::NOT_FOUND.into_response();
        }
        answer(path)
    });
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    socket.display().to_string()
}

fn answer(path: &str) -> Response {
    let body: Value = match path {
        "/version" => json!({"Version": "28.0.0", "Components": [{"Name": "Engine"}]}),
        "/info" => json!({"CgroupVersion": "2", "MemoryLimit": true, "CpuCfsQuota": true,
            "PidsLimit": true, "SecurityOptions": ["name=apparmor", "name=seccomp,profile=builtin"]}),
        "/containers/json" | "/networks" => json!([]),
        path if path.starts_with("/networks/slimm-probe-") => {
            let mut network = isolated_network("probe", serde_json::Map::new());
            network["IPAM"] = json!({"Config": [{"Subnet": "172.30.0.0/16"}]});
            network
        }
        _ => json!({"Id": "sha256:abc", "Internal": false}),
    };
    axum::Json(body).into_response()
}

/// What the server is told when it asks for the connector.
async fn refusal(said: (StatusCode, &'static str), body: &str) -> Value {
    let dir = TestDir::new("slimm-sup-pull");
    let socket = runtime(&dir, said);
    let config = config(&dir.0, &[("SLIMM_RUNTIME_SOCKET", &socket)]);
    let client = Client::new(&config.socket);
    start(config, "aaaaaaaaaaaaaaaa").await;
    let (_, hello) = client.get("/v1/hello").await;
    assert_eq!(hello["ready"], true, "{hello}");
    client.post(PATH, body).await.1
}

#[tokio::test]
async fn an_image_that_is_not_allowed_is_a_policy_refusal() {
    let elsewhere = fixture("create.request.json").replace("ghcr.io/slim-m-org/", "evil.example/");
    let answer = refusal((StatusCode::OK, ""), &elsewhere).await;
    assert_eq!(answer["error"], "policy", "{answer}");
}

#[tokio::test]
async fn a_short_fault_of_the_image_store_is_asked_again() {
    let body = fixture("create.request.json");
    for said in [
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            "toomanyrequests: slow down",
        ),
        (
            StatusCode::INTERNAL_SERVER_ERROR,
            "received unexpected HTTP status: 503",
        ),
    ] {
        let answer = refusal(said, &body).await;
        assert_eq!(answer["error"], "runtime_unavailable", "{answer}");
    }
}
