// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tests of the free space floor.

use super::*;

const GIB: u64 = 1 << 30;

fn media_with_floor(bytes: u64) -> Media {
    Media::for_tests().with_min_free_bytes(Some(bytes))
}

#[test]
fn only_bytes_not_yet_written_count_against_the_floor() {
    let media = media_with_floor(2 * GIB);
    let volume = (3 * GIB, 100 * GIB);
    assert!(media.floor_breached(volume, GIB + 1, 0));
    assert!(!media.floor_breached(volume, 0, 0));
    assert!(!media.floor_breached(volume, GIB / 2, 0));
}

#[test]
fn what_open_sessions_still_have_to_write_is_what_the_floor_subtracts() {
    let media = media_with_floor(2 * GIB);
    let volume = (2_600_000_000, 100 * GIB);
    assert!(media.floor_breached(volume, 0, GIB));
    assert!(!media.floor_breached(volume, 0, 100_000_000));
}

#[tokio::test]
async fn a_held_file_already_on_the_volume_is_not_charged_to_the_floor_again() {
    let media = media_with_floor(2 * GIB);
    let received = media.reserve(GIB, 0);
    let coming = media.reserve(30, 20);
    let pending = media.pending_bytes(None, 0).await.unwrap();
    assert_eq!((pending.declared, pending.unwritten), (GIB + 30, 20));
    drop((received, coming));
    let pending = media.pending_bytes(None, 0).await.unwrap();
    assert_eq!((pending.declared, pending.unwritten), (0, 0));
}

#[test]
fn a_floor_that_is_off_never_refuses() {
    let media = Media::for_tests().with_min_free_bytes(Some(0));
    assert!(!media.floor_breached((0, GIB), GIB, GIB));
}
