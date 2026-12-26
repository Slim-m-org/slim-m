// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Everything of a small workspace from 2014, compared by hand with what is here afterwards.

use serde_json::{Value, json};
use slimm_fake_slack::small::BEGAN;

use super::world::{Desk, told};

type Row = (String, String, i64, Option<i64>);

#[tokio::test(flavor = "multi_thread")]
async fn a_whole_workspace_arrives() {
    let desk = Desk::new("slack-whole").await;
    let done = desk.copy(&desk.small(false)).await;
    assert_eq!(
        (&done["origin"], &done["guild_name"]),
        (&json!("slack"), &json!("Harbour"))
    );

    let rows: Vec<Row> = sqlx::query_as(
        "SELECT u.display_name, m.content, m.created_at, m.edited_at FROM messages m
           JOIN channels c ON c.id = m.channel_id JOIN users u ON u.id = m.author_id
          WHERE c.name = 'general' AND m.deleted_at IS NULL ORDER BY m.seq",
    )
    .fetch_all(&desk.pool)
    .await
    .unwrap();
    let times: Vec<i64> = rows.iter().map(|row| row.2 / 1000 - BEGAN).collect();
    assert_eq!(
        times,
        [10, 20, 40, 50, 60, 70, 80, 90, 1_700_000_000 - BEGAN]
    );
    let texts: Vec<(&str, &str)> = rows.iter().map(|r| (r.0.as_str(), r.1.as_str())).collect();
    assert_eq!(texts[1], ("Ben Okoro", "Which boat?"));
    assert_eq!(texts[2], ("ann", "Decided: blue"));
    assert_eq!(texts[3], ("Cem Aydin", "fixed text"));
    assert_eq!(rows[3].3, Some((BEGAN + 55) * 1000));
    assert_eq!(texts[7], ("Ben Okoro", "_waves_"));
    assert!(
        texts[0].1.starts_with("Hello **all**, see <#"),
        "{}",
        texts[0].1
    );
    assert!(
        texts[0]
            .1
            .contains("& [the plan](https://harbour.example/a?b=1&c=2)"),
        "{}",
        texts[0].1
    );

    assert_eq!(
        desk.said("old-crew").await,
        [("Ben Okoro".to_owned(), "bye".to_owned())]
    );
    let thread = "SELECT COUNT(*) FROM messages m JOIN channels c ON c.id = m.channel_id
                   WHERE c.parent_message_id IS NOT NULL AND m.deleted_at IS NULL";
    assert_eq!(desk.count(thread).await, 2);
    assert_eq!(desk.count("SELECT COUNT(*) FROM pinned_messages").await, 1);
    // One of two files was there, and one was gone already.
    assert_eq!(
        desk.count("SELECT COUNT(*) FROM message_attachments").await,
        1
    );
    assert_eq!(told(&done, "slack_files_gone"), 1);
    assert!(told(&done, "slack_system") >= 1);
    let pictures = "SELECT COUNT(*) FROM users WHERE avatar_updated_at IS NOT NULL";
    assert_eq!(desk.count(pictures).await, 1);

    // Nothing that says how to reach somebody is anywhere, and no trace of the file is left.
    for (table, column) in [
        ("messages", "content"),
        ("imported_people", "keep"),
        ("users", "username"),
        ("discord_objects", "raw"),
    ] {
        let sql = format!(
            "SELECT COUNT(*) FROM {table} WHERE {column} LIKE '%harbour.example/%' AND {column} LIKE '%@harbour%' OR {column} LIKE '%555 0100%'"
        );
        let found: i64 = sqlx::query_scalar(sqlx::AssertSqlSafe(sql))
            .fetch_one(&desk.pool)
            .await
            .unwrap();
        assert_eq!(found, 0, "{table}");
    }
    desk.nothing_lies_around().await;
    assert_eq!(desk.count("SELECT COUNT(*) FROM slack_exports").await, 0);
    let words = done.to_string();
    assert!(!words.contains("Discord"), "{words}");
}

#[tokio::test(flavor = "multi_thread")]
async fn reactions_and_the_words_of_apps_arrive() {
    let desk = Desk::new("slack-cards").await;
    desk.copy(&desk.small(false)).await;
    let reactions: Vec<(String, i64)> =
        sqlx::query_as("SELECT emoji, count FROM imported_reactions ORDER BY emoji")
            .fetch_all(&desk.pool)
            .await
            .unwrap();
    assert_eq!(reactions, [("\u{1f44d}\u{1f3fc}".to_owned(), 1)]);
    let (_, all) = desk.ask(("GET", "/discord-import"), Value::Null).await;
    assert_eq!(all["copied"]["guild_name"], "Harbour");
    let shown: Vec<(Option<String>, String)> = sqlx::query_as(
        "SELECT p.display_name, p.username FROM users p WHERE p.username LIKE '%@slack' ORDER BY 2",
    )
    .fetch_all(&desk.pool)
    .await
    .unwrap();
    assert!(shown.iter().any(|(_, name)| name == "ben@slack"));
}

#[tokio::test(flavor = "multi_thread")]
async fn private_channels_stay_private_and_direct_messages_stay_behind() {
    let desk = Desk::new("slack-full").await;
    let done = desk.copy(&desk.small(true)).await;
    assert_eq!(desk.said("captains").await.len(), 1);
    assert_eq!(told(&done, "slack_direct"), 2);
    let between = "SELECT COUNT(*) FROM messages WHERE content LIKE 'only between%'";
    assert_eq!(desk.count(between).await, 0);

    // Somebody who joins sees the public ones and not that one.
    let store = &desk.state.store;
    let guest = store.create_user("guest", "Guest").await.unwrap().id;
    let token = store.open_session(guest, "cli").await.unwrap().access_token;
    let (_, seen) = desk.ask_as(&token, ("GET", "/channels"), Value::Null).await;
    let seen = seen.to_string();
    assert!(
        seen.contains("general") && !seen.contains("captains"),
        "{seen}"
    );
}

#[tokio::test(flavor = "multi_thread")]
async fn an_emoji_of_the_same_name_is_used() {
    let desk = Desk::new("slack-emoji").await;
    let form = axum::extract::Request::builder()
        .method("POST")
        .uri("/emoji?name=harbour")
        .header("authorization", format!("Bearer {}", desk.token))
        .header("content-type", "image/png");
    let picture = axum::body::Body::from(slimm_fake_slack::files::picture());
    let app = slimm_server::http::router(desk.state.clone());
    let made = tower::ServiceExt::oneshot(app, form.body(picture).unwrap()).await;
    assert!(made.unwrap().status().is_success());
    desk.copy(&desk.small(false)).await;
    let own = "SELECT COUNT(*) FROM imported_reactions r JOIN custom_emoji e
                ON lower(hex(e.id)) = replace(r.emoji, '-', '') WHERE e.name = 'harbour' AND r.count = 2";
    assert_eq!(desk.count(own).await, 1);
}
