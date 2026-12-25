// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which stored files are sent to the store of the second place, and which copies may go from it.

use slimm_server::media::{LedgerChange, Placement};
use slimm_server::store::{SecondFile, Store};

use crate::support;

fn placement(name: &str, byte: u8) -> Placement {
    Placement {
        stored_name: name.to_owned(),
        stored_size: 1,
        stored_sha256: [byte; 32],
    }
}

async fn send(store: &Store, name: &str, byte: u8) -> SecondFile {
    let at = store.begin_second_file(name).await.unwrap();
    let name = name.to_owned();
    let file = SecondFile { name, at };
    store.end_second_file(&file, &[byte; 32]).await.unwrap();
    file
}

#[tokio::test]
async fn what_is_missing_is_sent_and_only_what_nobody_needs_is_dropped() {
    let (store, _guard) = support::new_store("slimm-second-files").await;
    let picture = |byte| LedgerChange::ProfilePlaced {
        name: "ann".to_owned(),
        placement: placement("ann.sealed", byte),
    };
    store.apply_ledger_change(picture(1)).await.unwrap();
    let missing = store.second_files_missing(9).await.unwrap();
    assert_eq!(missing, ["ann.sealed"]);
    // One that never arrived does not count, and goes once a later one is there.
    let lost = store.begin_second_file("ann.sealed").await.unwrap();
    assert_eq!(store.second_file("ann.sealed").await.unwrap(), None);
    let first = send(&store, "ann.sealed", 1).await;
    assert!(first.at > lost);
    let dropped = store.second_files_to_drop().await.unwrap();
    assert_eq!(dropped.iter().map(|it| it.at).collect::<Vec<_>>(), [lost]);
    store.forget_second_files(&dropped).await.unwrap();
    assert!(!store.second_files_wait().await.unwrap());

    // Another picture: the old one stays until the new one is there.
    store.apply_ledger_change(picture(2)).await.unwrap();
    let missing = store.second_file_missing("ann.sealed").await.unwrap();
    assert_eq!(missing, Some(true));
    assert_eq!(store.second_files_to_drop().await.unwrap(), []);
    let second = send(&store, "ann.sealed", 2).await;
    assert_eq!(store.second_files_to_drop().await.unwrap(), [first]);
    let newest = store.second_file("ann.sealed").await.unwrap();
    assert_eq!(newest, Some(second));

    let name = "ann".to_owned();
    let gone = LedgerChange::ProfileRemoved { name };
    store.apply_ledger_change(gone).await.unwrap();
    assert_eq!(store.second_files_to_drop().await.unwrap().len(), 2);
}

#[tokio::test]
async fn many_begun_and_ended_together_are_as_if_each_was_alone() {
    let (store, _guard) = support::new_store("slimm-second-many").await;
    for (name, byte) in [("ann", 1), ("ben", 2)] {
        let placed = LedgerChange::ProfilePlaced {
            name: name.to_owned(),
            placement: placement(&format!("{name}.sealed"), byte),
        };
        store.apply_ledger_change(placed).await.unwrap();
    }
    let before = store.begin_second_file("ann.sealed").await.unwrap();
    let names = store.second_files_missing(9).await.unwrap();
    let begun = store.begin_second_files(names).await.unwrap();
    assert!(begun.iter().find(|it| it.name == "ann.sealed").unwrap().at > before);
    assert_eq!(store.second_files_missing(9).await.unwrap().len(), 2);
    let ended: Vec<_> = begun
        .into_iter()
        .map(|file| {
            let byte = if file.name == "ann.sealed" { 1 } else { 2 };
            (file, [byte; 32])
        })
        .collect();
    store.end_second_files(&ended[..1]).await.unwrap();
    let missing = store.second_files_missing(9).await.unwrap();
    assert_eq!(missing, [ended[1].0.name.clone()]);
    store.end_second_files(&ended[1..]).await.unwrap();
    assert_eq!(store.second_files_missing(9).await.unwrap().len(), 0);
}
