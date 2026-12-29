// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Declining a group call stops the ringing on every device of whoever declined, and nobody else's.

use std::net::SocketAddr;
use std::time::Duration;

use axum::http::StatusCode;

use crate::group_dms::rig::*;
use crate::support::ws::{Client, assert_no_frame_of_type, connect, serve, wait_for_frame};

async fn socket(h: &Harness, addr: SocketAddr, who: &Person) -> Client {
    let ctx = h.store.authenticate(&who.token).await.unwrap().unwrap();
    let (ticket, _) = h.store.mint_ws_ticket(&ctx).await.unwrap();
    connect(addr, &ticket).await
}

#[tokio::test]
async fn a_decline_ends_the_ring_on_the_decliners_own_devices_alone() {
    let h = harness().await;
    let _admin = person(&h, "admin").await;
    let (a, b, c) = (
        person(&h, "alice").await,
        person(&h, "bob").await,
        person(&h, "carol").await,
    );
    let channel = group_of(&h, &a, &[&b, &c]).await;
    let addr = serve(h.state.clone()).await;
    let mut phone = socket(&h, addr, &b).await;
    let mut computer = socket(&h, addr, &b).await;
    let mut caller = socket(&h, addr, &a).await;
    let mut other = socket(&h, addr, &c).await;
    assert_eq!(ring(&h, &channel, &a).await, StatusCode::OK);

    decline(&h, &channel, &b).await;

    for device in [&mut phone, &mut computer] {
        let ended = wait_for_frame(device, "call.ring_ended", Duration::from_secs(5)).await;
        let ended = ended.expect("the decliner's own device rings on");
        assert_eq!(ended["outcome"], "declined");
        assert_eq!(ended["channel_id"], channel.as_str());
    }
    assert_no_frame_of_type(&mut caller, "call.ring_ended").await;
    assert_no_frame_of_type(&mut other, "call.ring_ended").await;
}
