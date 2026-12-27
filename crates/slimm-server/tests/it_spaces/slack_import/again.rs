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

async fn remove(desk: &Desk) {
    let body = json!({ "guild_name": "Harbour" });
    let (status, answer) = desk.ask(("POST", "/discord-import/removal"), body).await;
    assert_eq!(status, StatusCode::ACCEPTED, "{answer}");
    let began = std::time::Instant::now();
    let open = "SELECT COUNT(*) FROM discord_removals WHERE finished_at IS NULL";
    while desk.count(open).await > 0 {
        assert!(began.elapsed().as_secs() < 60, "still removing");
        tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    }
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
    remove(&desk).await;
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
    assert!(
        !desk.database_holds("xoxe").await,
        "the key was written down"
    );
    let once = "SELECT COUNT(*) FROM discord_import_files
        WHERE tries = 1 AND problem = 'the link in the export has expired. Make a new export and copy again'";
    assert_eq!(desk.count(once).await, 2, "a dead link is tried once");
    desk.copy(&desk.small(false)).await;
    assert_eq!(desk.count(attached).await, 1);
    assert!(
        !desk.database_holds("xoxe").await,
        "the key was written down"
    );
}

/// Short threads are written many at once; the long one goes by itself.
#[tokio::test(flavor = "multi_thread")]
async fn every_answer_is_in_its_own_thread_in_order() {
    const THREADS: i64 = 60;
    let desk = Desk::new("slack-threads").await;
    let answers = |n: i64| if n == 7 { 230 } else { 1 + n % 4 };
    let at = |n: i64, k: i64| format!("{}.000100", 1_700_050_000 + n * 300 + k);
    let mut day = Vec::new();
    for n in 0..THREADS {
        for k in 0..=answers(n) {
            day.push(json!({
                "type": "message", "user": if k % 2 == 0 { "U0ANN" } else { "U0BEN" },
                "text": format!("t{n:03} a{k:03}"), "ts": at(n, k), "thread_ts": at(n, 0),
            }));
        }
    }
    let mut files = small::export(&desk.at, false);
    files.push(("general/2023-11-15.json".to_owned(), json!(day)));
    let zip = small::packed(&files);
    desk.copy(&zip).await;
    let right = "SELECT COUNT(*) FROM messages m JOIN channels c ON c.id = m.channel_id
        JOIN messages top ON top.id = c.parent_message_id
        WHERE m.content LIKE 't___ a___' AND substr(m.content, 1, 4) = substr(top.content, 1, 4)
          AND top.content LIKE '% a000'
          AND CAST(substr(m.content, 7) AS INTEGER) =
              (SELECT COUNT(*) FROM messages o WHERE o.channel_id = m.channel_id AND o.seq <= m.seq)";
    let expected: i64 = (0..THREADS).map(answers).sum();
    assert_eq!(desk.count(right).await, expected);
    let first = all(&desk).await;
    desk.copy(&zip).await;
    assert_eq!(all(&desk).await, first);

    // One thread has the words of a member in it, and stays with them and nothing else.
    let used = "UPDATE messages SET author_id = (SELECT id FROM users u WHERE NOT EXISTS
                   (SELECT 1 FROM imported_people p WHERE p.user_id = u.id) LIMIT 1)
                 WHERE content = 't020 a001'";
    sqlx::query(used).execute(&desk.pool).await.unwrap();
    remove(&desk).await;
    let threads = "SELECT COUNT(*) FROM channels WHERE parent_message_id IS NOT NULL";
    let words =
        "SELECT COUNT(*) FROM messages WHERE content LIKE 't___ a___' AND deleted_at IS NULL";
    assert_eq!((desk.count(threads).await, desk.count(words).await), (1, 1));
    let broken = "SELECT COUNT(*) FROM pragma_foreign_key_check";
    assert_eq!(desk.count(broken).await, 0);
}
