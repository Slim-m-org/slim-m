// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The same workspace once more, a narrower and a newer export of it, and taking it out again.

use axum::http::StatusCode;
use serde_json::json;
use slimm_fake_slack::small;

use super::world::Desk;

const MESSAGES: &str = "SELECT COUNT(*) FROM messages WHERE deleted_at IS NULL";
const EVERYTHING: [&str; 6] = [
    MESSAGES,
    "SELECT COUNT(*) FROM channels",
    "SELECT COUNT(*) FROM users",
    "SELECT COUNT(*) FROM message_attachments",
    "SELECT COUNT(*) FROM imported_reactions",
    "SELECT COUNT(*) FROM pinned_messages",
];

async fn all(desk: &Desk) -> Vec<i64> {
    let mut counts = Vec::new();
    for sql in EVERYTHING {
        counts.push(desk.count(sql).await);
    }
    counts
}

#[tokio::test(flavor = "multi_thread")]
async fn the_same_file_twice_adds_nothing() {
    let desk = Desk::new("slack-twice").await;
    let zip = desk.small(true);
    desk.copy(&zip).await;
    let first = all(&desk).await;
    desk.copy(&zip).await;
    assert_eq!(all(&desk).await, first);
}

#[tokio::test(flavor = "multi_thread")]
async fn a_narrower_export_takes_nothing_away_and_a_newer_one_adds() {
    let desk = Desk::new("slack-narrower").await;
    desk.copy(&desk.small(true)).await;
    let first = desk.count(MESSAGES).await;
    let mut files = small::export(&desk.at, false);
    files.retain(|(name, _)| !name.starts_with("general/2014") && !name.starts_with("old-crew/"));
    let newer =
        json!([{ "type": "message", "user": "U0BEN", "text": "news", "ts": "1710000000.000100" }]);
    files.push(("general/2024-03-09.json".to_owned(), newer));
    desk.copy(&small::packed(&files)).await;
    assert_eq!(desk.count(MESSAGES).await, first + 1);
    assert_eq!(desk.said("general").await.last().unwrap().1, "news");
}

#[tokio::test(flavor = "multi_thread")]
async fn a_removal_leaves_nothing() {
    let desk = Desk::new("slack-removed").await;
    let store = &desk.state.store;
    store.create_channel("lobby", "text").await.unwrap();
    let before = all(&desk).await;
    desk.copy(&desk.small(true)).await;
    let body = json!({ "guild_name": "Harbour" });
    let (status, answer) = desk.ask(("POST", "/discord-import/removal"), body).await;
    assert_eq!(status, StatusCode::ACCEPTED, "{answer}");
    let began = std::time::Instant::now();
    let open = "SELECT COUNT(*) FROM discord_removals WHERE finished_at IS NULL";
    while desk.count(open).await > 0 {
        assert!(began.elapsed().as_secs() < 60, "still removing");
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
    assert_eq!(all(&desk).await, before);
    for sql in [
        "SELECT COUNT(*) FROM imported_people",
        "SELECT COUNT(*) FROM discord_imports",
        "SELECT COUNT(*) FROM discord_channels",
        "SELECT COUNT(*) FROM discord_objects",
        "SELECT COUNT(*) FROM slack_exports",
    ] {
        assert_eq!(desk.count(sql).await, 0, "{sql}");
    }
    desk.copy(&desk.small(true)).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_newer_export_brings_files_whose_link_had_run_out() {
    let desk = Desk::new("slack-files-again").await;
    let mut files = small::export(&desk.at, false);
    for (_, value) in &mut files {
        let old = value.to_string().replace("xoxe-made-up", "xoxe-expired");
        *value = serde_json::from_str(&old).unwrap();
    }
    desk.copy(&small::packed(&files)).await;
    desk.nothing_lies_around().await;
    let attached = "SELECT COUNT(*) FROM message_attachments";
    assert_eq!(desk.count(attached).await, 0);
    let with_key = "SELECT COUNT(*) FROM discord_import_files WHERE address LIKE '%xoxe%'";
    assert_eq!(desk.count(with_key).await, 0);
    desk.copy(&desk.small(false)).await;
    assert_eq!(desk.count(attached).await, 1);
}
