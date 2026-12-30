// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The AFK move beside an AFK channel whose calls are end-to-end encrypted.

use std::time::Instant;

use axum::http::StatusCode;
use slimm_server::config::EncryptedCalls;
use slimm_server::ids::{ChannelId, UserId};
use slimm_server::store::{AfkAction, AfkSettings, ChannelPatch};
use slimm_server::voice::room_for_channel;
use tower::ServiceExt;

use super::{MINUTE, World, removed_identities, seat, settle, world};
use crate::support;
use support::app::request_authed as request;
use support::encrypted_world::{NEW_APP, OLD_APP};

mod by_hand;

/// A server with encrypted calls, a normal lounge and an AFK channel that is encrypted.
async fn encrypted_afk(name: &str) -> (World, ChannelId, ChannelId) {
    let mut w = world(name).await;
    w.voice = w.voice.clone().with_encrypted_calls(EncryptedCalls::All);
    w.router = support::app::builder(w.store.clone())
        .voice(w.voice.clone())
        .router();
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap().id;
    let afk = w.store.create_channel("afk", "voice").await.unwrap().id;
    let patch = ChannelPatch {
        call_encrypted: Some(true),
        ..ChannelPatch::default()
    };
    let changed = w.store.update_channel_settings(afk, patch).await;
    assert!(changed.unwrap().is_some());
    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Move,
            channel_id: Some(afk),
        },
    )
    .await;
    (w, lounge, afk)
}

/// Asks to join `channel` with an app that says `app` about itself.
async fn token(w: &World, user: UserId, channel: ChannelId, app: &str) -> StatusCode {
    let session = w.store.open_session(user, "cli").await.unwrap();
    let uri = format!("/channels/{channel}/voice/token{app}");
    let asked = request("POST", &uri, &session.access_token, None);
    w.router.clone().oneshot(asked).await.unwrap().status()
}

#[tokio::test]
async fn whoever_could_not_join_the_encrypted_afk_call_stays() {
    let (w, lounge, afk) = encrypted_afk("slimm-afk-encrypted").await;
    let start = Instant::now();
    let old = seat(&w, lounge, start).await;
    let new = seat(&w, lounge, start).await;
    let unknown = seat(&w, lounge, start).await;
    let everybody = [old, new, unknown];
    w.recorder.seat_in(&room_for_channel(lounge), &everybody);
    w.recorder.seat_in(&room_for_channel(afk), &[]);
    assert_eq!(token(&w, old, lounge, OLD_APP).await, StatusCode::OK);
    assert_eq!(token(&w, new, lounge, NEW_APP).await, StatusCode::OK);

    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    assert_eq!(removed_identities(&w), vec![new.to_string()]);
    assert_eq!(token(&w, old, afk, OLD_APP).await, StatusCode::CONFLICT);
    assert_eq!(token(&w, new, afk, NEW_APP).await, StatusCode::OK);
}

/// Being in an encrypted call says it too, also when the token was asked for before a restart.
#[tokio::test]
async fn somebody_from_an_encrypted_call_is_moved_into_another() {
    let (w, lounge, afk) = encrypted_afk("slimm-afk-from-encrypted").await;
    let start = Instant::now();
    let user = seat(&w, lounge, start).await;
    w.recorder.seat_in(&room_for_channel(afk), &[]);
    w.voice.begin_call(lounge, None);
    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;
    assert_eq!(removed_identities(&w), vec![user.to_string()]);
}
