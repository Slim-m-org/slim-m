// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A write whose caller leaves is still carried out and announced; see `http::finish_writes`.

use std::time::Duration;

use futures_util::FutureExt;
use serde_json::json;
use slimm_server::hub::{Event, Hub};
use tower::ServiceExt;

use crate::support::app::{TestApp, request_json};

/// Left after more and more steps of its work, it is either not done at all or done and announced.
#[tokio::test]
async fn a_write_whose_caller_has_left_is_never_stored_in_silence() {
    let hub = Hub::new();
    let app = TestApp::start_with("writes-finish", |state| state.hub(hub.clone())).await;
    let mut events = hub.subscribe();
    let mut finished_alone = 0;
    for steps in 1..=8 {
        let name = format!("After {steps}");
        let edit = json!({ "display_name": name });
        let request = request_json("PATCH", "/me", &app.member.token, edit);
        let mut answer = Box::pin(app.router.clone().oneshot(request));
        let mut is_answered = false;
        for _ in 0..steps {
            if !is_answered {
                is_answered = (&mut answer).now_or_never().is_some();
            }
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
        drop(answer);
        tokio::time::sleep(Duration::from_millis(200)).await;

        let member = app.store.user_profile(app.member.id).await.unwrap();
        let is_stored = member.unwrap().display_name == name;
        let is_announced = std::iter::from_fn(|| events.try_recv().ok())
            .any(|event| matches!(event, Event::ProfileChanged(_)));
        assert_eq!(is_stored, is_announced, "left after {steps} steps");
        finished_alone += usize::from(is_stored && !is_answered);
    }
    assert!(finished_alone > 0, "no write was ever left in its middle");
}
