// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whoever hosts a Space asks whether anything was written in it, also when hundreds of thousands
//! of messages were copied. That goes from person to person, and never through all messages.

use sqlx::Row;

use crate::support;

/// The statement that `name` holds in the source of the store.
fn statement(name: &str) -> String {
    let source = include_str!("../../src/store/discord_import/own_words.rs");
    let begin = format!("const {name}: &str = \"");
    let from = source
        .find(&begin)
        .expect("the statement has another name now")
        + begin.len();
    let text = &source[from..];
    text[..text.find('"').unwrap()].to_owned()
}

#[tokio::test]
async fn the_words_of_a_space_are_found_by_their_authors() {
    let (_store, pool, _guard) = support::new_store_with_pool("own-words-plan").await;
    for name in ["AUTHORS", "BY_ONE"] {
        let sql = format!("EXPLAIN QUERY PLAN {}", statement(name));
        let rows = sqlx::query(sqlx::AssertSqlSafe(sql)).fetch_all(&pool).await;
        let plan: Vec<String> = rows.unwrap().iter().map(|row| row.get("detail")).collect();
        let reads = |table: &str| {
            let is_of = |step: &&String| step.split(' ').nth(1) == Some(table);
            plan.iter().filter(is_of).cloned().collect::<Vec<_>>()
        };
        let messages = [reads("messages"), reads("m")].concat();
        assert!(!messages.is_empty(), "{plan:?}");
        for step in messages {
            assert!(step.contains("INDEX messages_author"), "{name}: {plan:?}");
        }
    }
}
