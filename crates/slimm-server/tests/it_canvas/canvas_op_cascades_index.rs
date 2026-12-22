// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Erasing a canvas object for good cascades into `canvas_op_cascades` by object id, so that
//! lookup must use an index and not scan every cascade row under the write lock.

use sqlx::{Row, query};

use crate::support;

#[tokio::test]
async fn the_cascade_from_a_deleted_object_seeks_by_index() {
    let (path, _guard) = support::TestDbGuard::new("slimm-cascade-index");
    let config = slimm_server::config::Config {
        port: 0,
        database_path: path,
        hash_concurrency: 2,
        ..slimm_server::config::Config::default()
    };
    let pool = slimm_server::db::connect(&config)
        .await
        .expect("connect + migrate");

    let plan: Vec<String> = query(
        "EXPLAIN QUERY PLAN SELECT 1 FROM canvas_op_cascades WHERE object_id = x'00112233445566778899aabbccddeeff'",
    )
    .fetch_all(&pool)
    .await
    .expect("plan")
    .iter()
    .map(|row| row.get::<String, _>("detail"))
    .collect();

    assert!(
        plan.iter()
            .any(|step| step.contains("canvas_op_cascades_object")),
        "the lookup scans the table: {plan:?}"
    );
}
