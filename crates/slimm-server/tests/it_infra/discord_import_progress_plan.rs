// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The settings ask for the progress of a copy every few seconds, so its files are counted from
//! two small indexes and never by reading the table.

use sqlx::Row;

use crate::support;

const COUNTS: [&str; 2] = [
    "SELECT COUNT(*) FROM discord_import_files WHERE problem IS NULL",
    "SELECT COUNT(*) FROM discord_import_files WHERE problem IS NOT NULL AND problem != 'left out'",
];

#[tokio::test]
async fn the_files_of_a_copy_are_counted_from_an_index() {
    let source = include_str!("../../src/store/discord_import/channels.rs");
    let (_store, pool, _guard) = support::new_store_with_pool("import-progress-plan").await;
    for sql in COUNTS {
        assert!(source.contains(sql), "the count reads otherwise now: {sql}");
        let plan: Vec<String> =
            sqlx::query(sqlx::AssertSqlSafe(format!("EXPLAIN QUERY PLAN {sql}")))
                .fetch_all(&pool)
                .await
                .unwrap()
                .iter()
                .map(|row| row.get("detail"))
                .collect();
        let counted = plan
            .iter()
            .filter(|step| step.contains("discord_import_files"));
        assert!(counted.clone().count() > 0, "{plan:?}");
        for step in counted {
            assert!(step.contains("USING COVERING INDEX"), "{plan:?}");
        }
    }
}
