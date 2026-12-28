// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What rests while a Space is read only neither keeps it awake nor wakes it.

use serde_json::json;

use super::rig::{Space, now_ms};

#[tokio::test]
async fn a_read_only_space_sleeps_over_what_nothing_would_do() {
    let space = Space::new("slimm-sleep-read-only").await;
    space.add_poll(now_ms() - 1000).await;
    let mut server = space.start_with(&[("SLIMM_READ_ONLY", "true")]);
    assert_eq!(
        server.ask("sleep"),
        json!({"sleep": true, "next_due_at": null})
    );
    server.ended();
    assert_eq!(space.ends_told().await, 0);
}
