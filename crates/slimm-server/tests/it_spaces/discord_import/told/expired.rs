// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The push when a copy that nobody went on with ends by itself.

use slimm_server::discord::import::expire;

use super::{Options, Phone, Side, Spec};

const DAYS_15: i64 = 15 * 24 * 60 * 60 * 1000;

#[tokio::test(flavor = "multi_thread")]
async fn the_owner_is_told_when_a_resting_copy_ends_by_itself() {
    let mut side = Side::new("import-told-expired", Spec::default()).await;
    side.with_keeper().await;
    let phone = Phone::of_owner(&mut side).await;
    side.begin_agreed().await;
    side.fake.faults().change(|plan| plan.latency_ms = 20);
    side.start(Options::default()).await;
    side.until(|s| s.progress.messages > 200).await;
    side.imports().pause(&side.state).await.unwrap();
    assert!(phone.titles().is_empty(), "paused by hand");

    sqlx::query("UPDATE discord_imports SET updated_at = updated_at - ?")
        .bind(DAYS_15)
        .execute(&side.pool)
        .await
        .unwrap();
    assert!(expire(&side.state).await.unwrap());
    assert_eq!(side.status().await.state, "failed");
    assert_eq!(phone.only_title().await, "The copy from Discord has ended");
}
