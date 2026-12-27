// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A second export is matched against every message already copied, a page at a time.

use sqlx::{AssertSqlSafe, Row};

use super::world::Desk;

/// What statistics say of a Space with 800,000 messages in 200 copied channels.
const LARGE: [(&str, &str, &str); 4] = [
    ("messages", "sqlite_autoindex_messages_1", "800000 1"),
    ("messages", "sqlite_autoindex_messages_2", "800000 81 1"),
    ("messages", "messages_channel_live", "800000 81 1"),
    ("discord_channels", "discord_channels_channel", "203 1"),
];

/// With statistics SQLite may start from the channels and sort all messages for every page.
#[tokio::test(flavor = "multi_thread")]
async fn a_page_of_numbers_walks_the_messages_in_order() {
    let desk = Desk::new("slack-numbers-plan").await;
    let mut conn = desk.pool.acquire().await.unwrap();
    for sql in ["ANALYZE", "DELETE FROM sqlite_stat1"] {
        sqlx::raw_sql(sql).execute(&mut *conn).await.unwrap();
    }
    for (table, index, stat) in LARGE {
        sqlx::query("INSERT INTO sqlite_stat1 VALUES (?, ?, ?)")
            .bind(table)
            .bind(index)
            .bind(stat)
            .execute(&mut *conn)
            .await
            .unwrap();
    }
    sqlx::raw_sql("ANALYZE sqlite_schema")
        .execute(&mut *conn)
        .await
        .unwrap();

    let source = include_str!("../../../src/store/discord_import/slack.rs");
    let begins = source.find("\"SELECT m.id, CASE").unwrap() + 1;
    let ends = begins + source[begins..].find('"').unwrap();
    let explain = format!("EXPLAIN QUERY PLAN {}", &source[begins..ends]);
    let plan: Vec<String> = sqlx::query(AssertSqlSafe(explain))
        .bind(uuid::Uuid::nil())
        .bind(i64::MAX)
        .bind(2000_i64)
        .fetch_all(&mut *conn)
        .await
        .unwrap()
        .iter()
        .map(|row| row.get("detail"))
        .collect();
    assert!(plan[0].starts_with("SEARCH m "), "{plan:?}");
    assert!(!plan.iter().any(|s| s.contains("TEMP B-TREE")), "{plan:?}");
}
