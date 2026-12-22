// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A ring ended by a request that is then dropped still leaves its call record.
//!
//! The ring is gone from memory once it ends, so a retry finds nothing to record.

use std::cell::Cell;
use std::time::Duration;

use slimm_server::hub::Event;
use tower::ServiceExt;

use super::call_records::{calls_in, harness, open_dm, ring};
use crate::support;
use support::app::{register_token_id as register, request_bare as request};
use support::dropped::drop_after_commit;

async fn record_after_drop(method: &str, path: &str, hang_up_as_caller: bool) -> Vec<String> {
    let h = harness().await;
    let (alice_token, _) = register(&h.store, "alice").await;
    let (bob_token, bob_id) = register(&h.store, "bob").await;
    let channel_id = open_dm(&h.app, &alice_token, &bob_id).await;
    ring(&h.app, &channel_id, &alice_token).await;
    let mut events = h.hub.subscribe();
    let ended = Cell::new(false);

    let token = if hang_up_as_caller {
        &alice_token
    } else {
        &bob_token
    };
    let uri = format!("/channels/{channel_id}/voice/{path}");
    let leave = h.app.clone().oneshot(request(method, &uri, Some(token)));
    drop_after_commit(leave, || {
        while let Ok(event) = events.try_recv() {
            let inner = match &event {
                Event::Stamped { event, .. } => event,
                other => other,
            };
            if matches!(inner, Event::CallRingEnded { .. }) {
                ended.set(true);
            }
        }
        let done = ended.get();
        async move {
            tokio::task::yield_now().await;
            done
        }
    })
    .await;

    for _ in 0..50 {
        let calls = calls_in(&h.app, &channel_id, &bob_token).await;
        if !calls.is_empty() {
            return calls
                .iter()
                .map(|c| c["call"]["outcome"].as_str().unwrap().to_owned())
                .collect();
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    Vec::new()
}

#[tokio::test]
async fn a_caller_hang_up_dropped_after_the_ring_ended_still_records_the_call() {
    let outcomes = record_after_drop("DELETE", "heartbeat", true).await;
    assert_eq!(outcomes, ["canceled"]);
}

#[tokio::test]
async fn a_decline_dropped_after_the_ring_ended_still_records_the_call() {
    let outcomes = record_after_drop("POST", "ring/decline", false).await;
    assert_eq!(outcomes, ["declined"]);
}
