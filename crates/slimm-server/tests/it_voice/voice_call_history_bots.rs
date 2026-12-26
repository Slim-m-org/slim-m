// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A bot is nobody's company in the call history: someone alone with the music is still alone.

use slimm_server::ids::{ChannelId, UserId};
use slimm_server::permissions::Permissions;
use slimm_server::store::{Store, VoiceEventKind};
use tower::ServiceExt;

use crate::support;
use support::app::{json_body, register_id_token, request_bare};

fn now_ms() -> i64 {
    let since = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    since.unwrap().as_millis() as i64
}

const MINUTE: i64 = 60_000;

async fn ten_minutes(store: &Store, channel: ChannelId, start: i64, who: &[UserId]) {
    for (kind, at) in [
        (VoiceEventKind::Joined, start),
        (VoiceEventKind::Left, start + 10 * MINUTE),
    ] {
        for (i, user) in who.iter().enumerate() {
            store
                .record_voice_event(channel, *user, kind, at + i as i64)
                .await
                .unwrap();
        }
    }
}

#[tokio::test]
async fn a_call_with_only_a_bot_for_company_is_not_listed() {
    let (store, _guard) = support::new_store("slimm-call-history-bots").await;
    let (nia, token) = register_id_token(&store, "nia").await;
    let (ola, _) = register_id_token(&store, "ola").await;
    store.bootstrap_deployment(nia).await.unwrap();
    let dj = store
        .create_bot("dj", "DJ", Permissions::NONE, nia)
        .await
        .unwrap()
        .bot
        .user_id;
    let channel = store.create_channel("voice", "voice").await.unwrap().id;
    let start = now_ms() - 120 * MINUTE;
    ten_minutes(&store, channel, start, &[nia, ola, dj]).await;
    ten_minutes(&store, channel, start + 60 * MINUTE, &[nia, dj]).await;

    let app = support::app::builder(store.clone()).router();
    let uri = format!("/channels/{channel}/voice/calls");
    let response = app
        .oneshot(request_bare("GET", &uri, Some(&token)))
        .await
        .unwrap();
    let body = json_body(response).await;

    let starts: Vec<_> = body["calls"]
        .as_array()
        .unwrap()
        .iter()
        .map(|c| c["started_at"].as_i64().unwrap())
        .collect();
    assert_eq!(starts, [start], "{body}");
}
