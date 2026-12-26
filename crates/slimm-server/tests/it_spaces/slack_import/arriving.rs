// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The way of the file: parts, limits, files that are none, and a server that stops meanwhile.

use axum::http::StatusCode;
use serde_json::{Value, json};
use slimm_fake_slack::zip::{Raw, of};

use super::world::Desk;

#[tokio::test(flavor = "multi_thread")]
async fn it_arrives_in_parts_over_a_restart() {
    let mut desk = Desk::new("slack-parts").await;
    let zip = desk.small(false);
    let (status, begun) = desk.begin(zip.len()).await;
    assert_eq!(status, StatusCode::CREATED);
    assert_eq!(begun["export"]["received"], 0);
    let half = zip.len() / 2;
    assert_eq!(desk.part(0, &zip[..half]).await.0, StatusCode::OK);
    // The answer was lost, so it is sent again.
    assert_eq!(desk.part(0, &zip[..half]).await.0, StatusCode::CONFLICT);
    let start = desk.ask(("POST", "/discord-import/start"), json!({})).await;
    assert_eq!(start.0, StatusCode::CONFLICT, "{}", start.1);

    desk.restarted().await;
    let import = desk.import().await;
    assert_eq!(
        (&import["state"], &import["export"]["received"]),
        (&json!("waiting"), &json!(half))
    );
    assert_eq!(desk.part(half, &zip[half..]).await.0, StatusCode::OK);
    let read = desk.until(&["ready", "failed"]).await;
    assert_eq!(read["state"], "ready", "{read:#}");
    let preview = &read["export"]["preview"];
    assert_eq!(
        (&preview["channels"], &preview["archived"]),
        (&json!(2), &json!(1)),
        "{preview}"
    );
    // What was read is kept, and the file it was read from is not.
    let id = read["id"].as_str().unwrap();
    assert!(
        desk.left_files()
            .iter()
            .all(|name| name.starts_with(&format!("{id}.index"))),
        "{:?}",
        desk.left_files()
    );

    desk.restarted().await;
    desk.start().await;
    let done = desk.until(&["done", "failed", "paused"]).await;
    assert_eq!(done["state"], "done", "{done:#}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_that_stopped_while_it_read_begins_again() {
    let mut desk = Desk::new("slack-reading").await;
    let zip = desk.small(false);
    desk.begin(zip.len()).await;
    desk.part(0, &zip).await;
    desk.restarted().await;
    let read = desk.until(&["ready", "failed"]).await;
    assert_eq!(read["state"], "ready", "{read:#}");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_file_that_is_no_export_says_so_and_goes() {
    let desk = Desk::new("slack-no-export").await;
    let other = of(&[Raw::deflated("holiday.txt", b"sun")]);
    let empty_workspace = of(&[Raw::deflated("../../users.json", b"[]")]);
    for (zip, words) in [
        (&b"not a zip at all, only words"[..], "zip"),
        (&other, "no Slack export"),
        (&empty_workspace, "no Slack export"),
    ] {
        let failed = desk.give(zip).await;
        assert_eq!(failed["state"], "failed", "{failed:#}");
        assert_eq!(failed["problem_code"], "export_unreadable");
        assert!(
            failed["problem"].as_str().unwrap().contains(words),
            "{failed:#}"
        );
        desk.nothing_lies_around().await;
    }
    // And another one can be chosen at once.
    desk.copy(&desk.small(false)).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn sizes_are_kept_to() {
    let desk = Desk::with_most("slack-sizes", 1000).await;
    assert_eq!(desk.begin(1001).await.0, StatusCode::PAYLOAD_TOO_LARGE);
    assert_eq!(desk.begin(0).await.0, StatusCode::BAD_REQUEST);
    assert_eq!(desk.begin(10).await.0, StatusCode::CREATED);
    // More than was announced is not taken, and does not lie around afterwards.
    assert_eq!(
        desk.part(0, &[7; 4000]).await.0,
        StatusCode::PAYLOAD_TOO_LARGE
    );
    let received = desk.import().await["export"]["received"].as_u64().unwrap();
    assert!(received <= 10, "{received}");
    let another = desk.begin(10).await;
    assert_eq!(another.0, StatusCode::CONFLICT, "{}", another.1);
    let (status, _) = desk.ask(("DELETE", "/discord-import"), Value::Null).await;
    assert_eq!(status, StatusCode::OK);
    desk.nothing_lies_around().await;
    assert_eq!(
        desk.part(received as usize, &[7; 2]).await.0,
        StatusCode::CONFLICT
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn only_the_owner_may() {
    let desk = Desk::new("slack-rights").await;
    let store = &desk.state.store;
    let other = store.create_user("other", "Other").await.unwrap().id;
    let token = store.open_session(other, "cli").await.unwrap().access_token;
    let body = json!({ "file_name": "a.zip", "size": 5 });
    for route in [
        ("POST", "/slack-import"),
        ("PUT", "/slack-import/file?offset=0"),
    ] {
        let (status, _) = desk.ask_as(&token, route, body.clone()).await;
        assert_eq!(status, StatusCode::FORBIDDEN, "{route:?}");
    }
    assert!(offers(&desk).await);
}

async fn offers(desk: &Desk) -> bool {
    let (_, version) = desk.ask(("GET", "/version"), Value::Null).await;
    version["capabilities"].to_string().contains("slack_import")
}

#[tokio::test(flavor = "multi_thread")]
async fn nobody_is_offered_what_is_off() {
    let mut desk = Desk::new("slack-off").await;
    desk.settings.is_on = false;
    desk.restarted().await;
    assert!(!offers(&desk).await);
    assert_eq!(desk.begin(5).await.0, StatusCode::NOT_FOUND);
    assert_eq!(desk.part(0, &[1]).await.0, StatusCode::NOT_FOUND);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_week_without_a_part_ends_it() {
    let desk = Desk::new("slack-week").await;
    desk.begin(10).await;
    desk.part(0, &[7; 4]).await;
    let week = 7 * 24 * 60 * 60 * 1000;
    sqlx::query("UPDATE discord_imports SET updated_at = updated_at - ?")
        .bind(week + 1000)
        .execute(&desk.pool)
        .await
        .unwrap();
    slimm_server::discord::import::expire(&desk.state)
        .await
        .unwrap();
    let ended = desk.import().await;
    assert_eq!(
        (&ended["state"], &ended["problem_code"]),
        (&json!("failed"), &json!("expired")),
        "{ended:#}"
    );
    desk.nothing_lies_around().await;
}
