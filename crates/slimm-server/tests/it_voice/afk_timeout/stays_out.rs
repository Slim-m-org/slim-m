// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Somebody put out for silence: only their own Join brings them back.

use std::time::Instant;

use slimm_server::ids::DeviceId;
use slimm_server::store::{AfkAction, AfkSettings};
use slimm_server::voice::VoiceDevice;

use super::{MINUTE, seat, settle, world};

/// Their network was down as the timeout ran out, so the app never heard that the call was over.
#[tokio::test]
async fn somebody_put_out_for_silence_is_not_brought_back_by_their_app() {
    let w = world("slimm-afk-stays-out").await;
    let lounge = w.store.create_channel("lounge", "voice").await.unwrap();
    settle(
        &w,
        AfkSettings {
            timeout_minutes: 1,
            action: AfkAction::Disconnect,
            channel_id: None,
        },
    )
    .await;
    let start = Instant::now();
    let user = seat(&w, lounge.id, start).await;
    let device = VoiceDevice {
        device_id: DeviceId::generate(),
        tab: None,
    };
    w.store.choose_call(user, lounge.id, &device).await.unwrap();

    slimm_server::afk_pass_at(&w.store, &w.voice, &w.hub, start + MINUTE * 2).await;

    let choice = w.store.call_choice(user).await.unwrap().unwrap();
    assert!(choice.is_removal(), "{choice:?}");
}
