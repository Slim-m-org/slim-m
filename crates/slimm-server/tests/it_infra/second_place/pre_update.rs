// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! An update of a database with a second place: no copy, which that place would write over.

use std::path::Path;

use super::rig::{Space, register};
use crate::pre_update_copy::database_of_the_old_server;

fn said(output: &std::process::Output) -> String {
    let all = [output.stdout.as_slice(), output.stderr.as_slice()].concat();
    String::from_utf8_lossy(&all).into_owned()
}

async fn older(prefix: &str, copy: &str) -> Space {
    let mut space = Space::new(prefix);
    database_of_the_old_server(&space.dir.join("data")).await;
    let database = super::plain(&space.database()).await;
    sqlx::raw_sql("PRAGMA journal_mode = WAL")
        .execute(&database)
        .await
        .unwrap();
    database.close().await;
    space.settings = vec![("SLIMM_PRE_UPDATE_COPY", copy.to_owned())];
    space
}

fn has_copies(database: &Path) -> bool {
    database.with_file_name("pre-update").exists()
}

#[tokio::test(flavor = "multi_thread")]
async fn an_update_with_a_second_place_makes_no_copy_and_says_why_unless_it_is_off() {
    for (copy, is_told) in [("on", true), ("off", false)] {
        let space = older("slimm-2nd-update", copy).await;
        let mut only = space.command();
        let updated = only.env("SLIMM_MIGRATE", "only").output().unwrap();
        assert!(updated.status.success(), "{}", said(&updated));
        let told = said(&updated).contains("its commits go to a second place");
        assert_eq!(told, is_told, "{copy}: {}", said(&updated));
        let mut server = space.start();
        register(&server).await;
        server.stop();
        assert!(!has_copies(&space.database()), "{copy}");
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_required_copy_stops_an_update_with_a_second_place() {
    let space = older("slimm-2nd-required", "required").await;
    let before = steps(&space).await;

    let stopped = space.command().output().unwrap();

    assert!(!stopped.status.success());
    let told = said(&stopped);
    assert!(told.contains("The update did not run"), "{told}");
    assert_eq!(steps(&space).await, before);
    assert!(!has_copies(&space.database()));
}

async fn steps(space: &Space) -> i64 {
    let pool = super::plain(&space.database()).await;
    let count = sqlx::query_scalar("SELECT count(*) FROM _sqlx_migrations");
    let count = count.fetch_one(&pool).await.unwrap();
    pool.close().await;
    count
}
