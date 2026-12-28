// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What only memory knew before the sleep and the next server still knows.

use std::time::{Duration, Instant};

use serde_json::json;

use super::rig::{Space, call};

#[tokio::test]
async fn a_finished_upload_is_still_answered_after_the_sleep_and_no_file_stays_behind() {
    let space = Space::new("slimm-sleep-memory").await;
    let (_, token) = space.add_person("ann").await;
    let mut server = space.start();
    let new = json!({"filename": "tea.txt", "size": 3});
    let (_, session) = call(&space, "POST", "/attachments/uploads", &token, Some(new)).await;
    let upload = format!("/attachments/uploads/{}", session["id"].as_str().unwrap());
    let url = format!("http://{}{upload}?offset=0", space.address());
    let part = reqwest::Client::new().put(url).bearer_auth(&token);
    let sent = part.body("Tea").timeout(Duration::from_secs(30)).send();
    assert!(sent.await.unwrap().status().is_success());
    let complete = format!("{upload}/complete");
    let (_, first) = call(&space, "POST", &complete, &token, None).await;
    assert!(first["id"].is_string(), "{first}");

    let mut answer = json!(null);
    let end = Instant::now() + Duration::from_secs(60);
    while answer["sleep"] != true {
        assert!(Instant::now() < end, "still awake: {answer}");
        tokio::time::sleep(Duration::from_millis(50)).await;
        answer = server.ask("sleep");
    }
    server.ended();
    let written = space.dir.join("asleep-memory");
    let sealed = std::fs::read_to_string(&written).unwrap();
    assert!(!sealed.contains(first["id"].as_str().unwrap()), "{sealed}");

    let _next = space.start();
    assert!(!written.exists(), "a crash must not bring it back");
    let (_, again) = call(&space, "POST", &complete, &token, None).await;
    assert_eq!(again["id"], first["id"]);
}
