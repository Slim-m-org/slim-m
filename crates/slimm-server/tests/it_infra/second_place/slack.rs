// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A copy from Slack makes a database of its own beside the uploads, which is no part of the Space.

use std::time::{Duration, Instant};

use serde_json::{Value, json};
use slimm_fake_slack::{files, small};

use super::rig::{Owner, Server, Space, call, register};

async fn until(server: &Server, owner: &Owner, state: &str) -> Value {
    let end = Instant::now() + Duration::from_secs(60);
    loop {
        let path = "/discord-import";
        let (_, all) = call(&server.address(), "GET", path, &owner.token, None).await;
        if all["import"]["state"] == state {
            return all;
        }
        assert!(Instant::now() < end, "still waiting for {state}: {all:#}");
        tokio::time::sleep(Duration::from_millis(250)).await;
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn an_export_of_slack_is_copied_on_a_server_with_a_second_place() {
    let at = files::serve().await.unwrap();
    let mut space = Space::new("slimm-second-slack");
    space.settings.push(("SLIMM_SLACK_FILES_URL", at.clone()));
    let mut server = space.start();
    let owner = register(&server).await;
    let zip = small::packed(&small::export(&at, true));
    let address = server.address();
    let begin = json!({ "file_name": "Harbour Slack export.zip", "size": zip.len() });
    let (status, answer) = call(&address, "POST", "/slack-import", &owner.token, Some(begin)).await;
    assert!(status < 300, "{status} {answer}");
    let sent = reqwest::Client::new()
        .put(format!("{address}/slack-import/file?offset=0"))
        .bearer_auth(&owner.token)
        .body(zip)
        .send()
        .await
        .unwrap();
    assert!(sent.status().is_success(), "{}", sent.text().await.unwrap());
    until(&server, &owner, "ready").await;
    let path = "/discord-import/start";
    let (status, answer) = call(&address, "POST", path, &owner.token, Some(json!({}))).await;
    assert!(status < 300, "{status} {answer}");
    until(&server, &owner, "done").await;
    // The export's own files are deleted after the copy says it is done.
    let imports = space.dir.join("data/media/imports");
    for _ in 0..600 {
        if std::fs::read_dir(&imports).unwrap().next().is_none() {
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(50)).await;
    }
    server.stop();

    let home = space.at_home("slimm.db").await;
    assert_eq!(space.at_copy("slimm.db").await, home);
    let left: Vec<_> = std::fs::read_dir(imports).unwrap().collect();
    assert!(left.is_empty(), "{left:?}");
}
