// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the relay does with a page that still sends when its connection is closed.

use std::time::{Duration, Instant};

use futures_util::SinkExt;
use serde_json::json;
use tokio_tungstenite::tungstenite::Message as WsMessage;

use crate::support::web_app_world::arena;

/// Closing over what it still sends would reset the connection, and the reason with it.
#[tokio::test]
async fn it_is_read_for_a_moment_and_not_reset() {
    let a = arena("slimm-wa-drain", 12).await;
    let bo = a.member("bo").await;
    let (mut noisy, _) = a.join(&bo).await;
    let frame = WsMessage::Text(json!({"t": "send", "to": "all", "d": 1}).to_string());
    // Over what it may send at once, so the relay closes it.
    for _ in 0..200 {
        noisy.send(frame.clone()).await.unwrap();
    }
    tokio::time::sleep(Duration::from_millis(200)).await;
    for _ in 0..5 {
        noisy.send(frame.clone()).await.expect("it was reset");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }

    let begun = Instant::now();
    while noisy.send(frame.clone()).await.is_ok() {
        assert!(begun.elapsed() < Duration::from_secs(5), "read for ever");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
}
