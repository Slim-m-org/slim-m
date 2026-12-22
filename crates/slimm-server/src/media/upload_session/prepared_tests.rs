// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a session claims from the free-space floor, and placing a session in two steps.
use super::tests::{body, dirs, finished, meta, on_disk, sealing_off_but_keyed};
use super::*;

#[tokio::test]
async fn a_session_charges_the_floor_only_for_the_parts_still_to_come() {
    let d = dirs();
    let id = d.uploads.create(meta(10)).await.unwrap();
    d.uploads.append(id, 0, body(&[b"hello"])).await.unwrap();

    let reserved = d
        .uploads
        .reserved_bytes(None, crate::store::now_ms())
        .await
        .unwrap();

    assert_eq!(
        reserved,
        Reserved {
            declared: 10,
            unwritten: 5
        }
    );
}

#[tokio::test]
async fn a_prepared_sealed_session_places_nothing_until_it_is_placed() {
    let mut d = dirs();
    let sealing = sealing_off_but_keyed(&mut d);
    let (id, done) = finished(&d, b"helloworld").await;
    sealing.set_enabled(true);

    let prepared = d.uploads.prepare(id, &done.hex_id).await.unwrap();
    assert!(on_disk(&d.root.join("attachments")).is_empty());

    d.uploads.place_prepared(prepared).await.unwrap();
    let placed = on_disk(&d.root.join("attachments"));
    assert_eq!(placed.len(), 1, "{placed:?}");
    assert!(!placed.contains(&done.hex_id));
    assert!(d.uploads.status(id).await.unwrap().is_none());
}
