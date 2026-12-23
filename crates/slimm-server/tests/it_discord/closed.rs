// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A server whose operator lets no bots written for Discord in.

use serde_json::{Value, json};
use slimm_server::hub::Hub;

use super::support::app::TestApp;

#[tokio::test]
async fn a_closed_server_has_none_of_it_and_says_so() {
    let hub = Hub::new();
    hub.listening_bots().close();
    let app = TestApp::start_with("discord-closed", |state| state.hub(hub)).await;
    let admin = &app.admin.token;
    for path in [
        "/api/v10/gateway",
        "/api/users/@me",
        "/gateway",
        "/gateway/voice",
        "/cdn/embed/avatars/0.png",
    ] {
        assert_eq!(app.call("GET", path, admin, None).await.0, 404, "{path}");
    }
    let (_, version) = app.call("GET", "/version", admin, None).await;
    let served = version["capabilities"].as_array().unwrap();
    assert!(!served.contains(&json!("discord_api")));
    assert!(
        served.contains(&json!("discord_claim_codes")),
        "copying goes on"
    );
    let (status, _) = app.call("GET", "/discord-import", admin, None).await;
    assert_eq!(status, 200);

    let bot = json!({"username": "helper", "permissions": 0});
    let (status, made) = app.call("POST", "/bots", admin, Some(bot)).await;
    assert!(status.is_success(), "{made}");
    assert_eq!(made["discord_token"], Value::Null);
    assert!(made["token"].is_string());
}
