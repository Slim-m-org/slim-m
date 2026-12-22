// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A whole server, compared id by id.

use slimm_fake_discord::Spec;
use slimm_server::discord::import::{Check, Options};

use super::world::Side;

#[tokio::test(flavor = "multi_thread")]
async fn a_server_arrives_whole_and_in_order() {
    let side = Side::new("import-whole", Spec::default()).await;
    side.begin_agreed().await;
    side.start(Options::default()).await;
    let status = side.done().await;
    side.assert_same().await;
    let report = status.report.unwrap();
    println!("{} messages, {} people", report.messages, report.people);
    for d in &report.differences {
        println!(
            "{:<24} {:<28} {:>5} {}",
            d.kind, d.subject, d.count, d.detail
        );
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_second_full_reading_changes_nothing() {
    let side = Side::new(
        "import-again",
        Spec {
            messages: 1500,
            ..Spec::default()
        },
    )
    .await;
    side.begin_agreed().await;
    side.start(Options {
        check: Check::Full,
        ..Options::default()
    })
    .await;
    let status = side.done().await;
    side.assert_same().await;
    let report = status.report.unwrap();
    assert!(
        report.differences.iter().all(|d| d.kind != "repaired"),
        "{:?}",
        report.differences
    );
}
