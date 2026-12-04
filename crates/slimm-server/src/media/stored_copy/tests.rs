// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use sha2::{Digest, Sha256};

use super::*;
use crate::data_key::DataKey;
use crate::media::blob_store::{opens_whole as opens, placement_of};
use crate::media::sealed_blob::{HEADER_BYTES, SEALED_CHUNK_BYTES, seal};

struct Dir(PathBuf);

impl Dir {
    fn new() -> Self {
        let dir = std::env::temp_dir().join(format!("slimm-stored-copy-{}", uuid::Uuid::now_v7()));
        std::fs::create_dir_all(&dir).unwrap();
        Self(dir)
    }
}

impl Drop for Dir {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn keys(seed: u8) -> Arc<BlobKeys> {
    Arc::new(BlobKeys::derive(&DataKey::from_bytes([seed; 32])))
}

fn plaintext(len: usize) -> (Vec<u8>, [u8; 32]) {
    let bytes: Vec<u8> = (0..len).map(|i| (i % 253) as u8).collect();
    let sha = Sha256::digest(&bytes).into();
    (bytes, sha)
}

/// Seals `plain` as `name` in `dir` and returns its row.
fn sealed(dir: &Dir, name: &str, keys: &BlobKeys, plain: &[u8]) -> Placement {
    std::fs::write(dir.0.join(name), seal(keys, plain)).unwrap();
    placement_of(&dir.0, name.to_owned()).unwrap()
}

fn flip(dir: &Dir, name: &str, at: impl Fn(usize) -> usize) {
    let path = dir.0.join(name);
    let mut bytes = std::fs::read(&path).unwrap();
    let at = at(bytes.len());
    bytes[at] ^= 1;
    std::fs::write(path, bytes).unwrap();
}

/// A keep as (the row to re-derive, whether this key names the copy); `None` for a replace.
fn kept(existing: Existing) -> Option<(Option<Placement>, bool)> {
    match existing.judge().unwrap() {
        Stored::Keep { record, named_here } => Some((record, named_here)),
        Stored::Replace => None,
    }
}

fn existing(dir: &Dir, row: Option<Placement>, keyed: Option<&str>, sha: [u8; 32]) -> Existing {
    Existing {
        dir: dir.0.clone(),
        row,
        keyed: keyed.map(str::to_owned),
        keys: Some(keys(1)),
        sha256: Some(sha),
    }
}

#[test]
fn a_file_opens_only_whole_and_holding_its_content() {
    let dir = Dir::new();
    let keys = keys(1);
    let (plain, sha) = plaintext(150_000);
    sealed(&dir, "whole", &keys, &plain);
    assert!(opens(&dir.0.join("whole"), &keys, Some(sha)));

    sealed(&dir, "tail", &keys, &plain);
    flip(&dir, "tail", |len| len - 1);
    assert!(!opens(&dir.0.join("tail"), &keys, Some(sha)));

    let other: Vec<u8> = plain.iter().map(|b| b ^ 0xFF).collect();
    sealed(&dir, "swapped", &keys, &other);
    assert!(opens(&dir.0.join("swapped"), &keys, None));
    assert!(!opens(&dir.0.join("swapped"), &keys, Some([0; 32])));

    let path = dir.0.join("truncated");
    std::fs::write(
        &path,
        &seal(&keys, &plain)[..HEADER_BYTES + SEALED_CHUNK_BYTES],
    )
    .unwrap();
    assert!(!opens(&path, &keys, Some(sha)));
    assert!(!opens(&dir.0.join("whole"), &self::keys(2), Some(sha)));
}

#[test]
fn an_empty_blob_has_its_one_chunk_checked() {
    let dir = Dir::new();
    let keys = keys(1);
    let (empty, sha) = plaintext(0);
    sealed(&dir, "empty", &keys, &empty);
    assert!(opens(&dir.0.join("empty"), &keys, Some(sha)));
    flip(&dir, "empty", |len| len - 1);
    assert!(!opens(&dir.0.join("empty"), &keys, Some(sha)));
}

#[test]
fn a_file_its_row_vouches_for_is_kept_without_a_new_row() {
    let dir = Dir::new();
    let (plain, sha) = plaintext(70_000);
    let row = sealed(&dir, "named", &keys(1), &plain);
    assert_eq!(
        kept(existing(&dir, Some(row), Some("named"), sha)),
        Some((None, true))
    );
}

#[test]
fn a_file_that_opens_under_a_stale_row_is_kept_and_its_row_rederived() {
    let dir = Dir::new();
    let (plain, sha) = plaintext(70_000);
    let mut row = sealed(&dir, "named", &keys(1), &plain);
    let actual = row.clone();
    row.stored_sha256 = [9; 32];
    let judged = kept(existing(&dir, Some(row), Some("named"), sha));
    assert_eq!(judged, Some((Some(actual), true)));
}

#[test]
fn a_damaged_file_or_a_dead_row_is_replaced() {
    let dir = Dir::new();
    let (plain, sha) = plaintext(70_000);
    let row = sealed(&dir, "named", &keys(1), &plain);
    flip(&dir, "named", |len| len / 2);
    assert_eq!(
        kept(existing(&dir, Some(row.clone()), Some("named"), sha)),
        None
    );

    std::fs::remove_file(dir.0.join("named")).unwrap();
    assert_eq!(kept(existing(&dir, Some(row), Some("named"), sha)), None);
}

#[test]
fn a_file_another_key_named_is_left_whatever_it_holds() {
    let dir = Dir::new();
    let (plain, sha) = plaintext(70_000);
    let row = sealed(&dir, "theirs", &keys(5), &plain);
    flip(&dir, "theirs", |len| len / 2);
    assert_eq!(
        kept(existing(&dir, Some(row), Some("ours"), sha)),
        Some((None, false))
    );
}

#[test]
fn without_keys_only_the_row_can_vouch() {
    let dir = Dir::new();
    let (plain, sha) = plaintext(70_000);
    let row = sealed(&dir, "named", &keys(1), &plain);
    let keyless = |row| Existing {
        keys: None,
        ..existing(&dir, row, None, sha)
    };
    assert_eq!(kept(keyless(Some(row.clone()))), Some((None, false)));

    flip(&dir, "named", |len| len / 2);
    assert_eq!(kept(keyless(Some(row))), None);
}
