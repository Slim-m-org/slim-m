// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use crate::data_key::DataKey;
use crate::media::Media;
use crate::media::sealed_blob::MAGIC;

const SHA: &str = "ab00000000000000000000000000000000000000000000000000000000000001";

fn sealing(on: bool) -> Sealing {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([7u8; 32])));
    sealing.set_enabled(on);
    sealing
}

fn names(media: &Media) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(&media.attachments_dir)
        .unwrap()
        .map(|entry| entry.unwrap().file_name().into_string().unwrap())
        .collect();
    names.sort();
    names
}

#[test]
fn sealing_on_writes_only_ciphertext_under_a_keyed_name() {
    let media = Media::for_tests();
    let dir = &media.attachments_dir;
    let sealing = sealing(true);
    let plain = b"the plaintext that must not reach the disk";
    write_sync(dir, BlobName::content(SHA), plain, &sealing).unwrap();

    let keyed = BlobName::content(SHA)
        .keyed(sealing.keys().unwrap())
        .unwrap();
    assert_eq!(names(&media), vec![keyed.clone()]);
    let stored = std::fs::read(dir.join(&keyed)).unwrap();
    assert!(!stored.windows(plain.len()).any(|w| w == plain));
    assert_eq!(
        open_sync(dir, BlobName::content(SHA), &sealing)
            .unwrap()
            .read_all()
            .unwrap(),
        plain
    );
}

#[test]
fn a_blob_sealed_earlier_still_reads_after_sealing_is_turned_off() {
    let media = Media::for_tests();
    let dir = &media.attachments_dir;
    let sealing = sealing(true);
    write_sync(dir, BlobName::Named("avatar"), b"face", &sealing).unwrap();
    sealing.set_enabled(false);
    assert_eq!(
        open_sync(dir, BlobName::Named("avatar"), &sealing)
            .unwrap()
            .read_all()
            .unwrap(),
        b"face"
    );
}

#[test]
fn an_overwrite_in_either_format_removes_the_other_so_no_stale_copy_wins() {
    let media = Media::for_tests();
    let dir = &media.attachments_dir;
    let sealing = sealing(true);
    let name = BlobName::Named("banner-u1");
    write_sync(dir, name, b"old", &sealing).unwrap();
    sealing.set_enabled(false);
    write_sync(dir, name, b"new", &sealing).unwrap();
    assert_eq!(names(&media), vec!["banner-u1".to_owned()]);
    assert_eq!(
        open_sync(dir, name, &sealing).unwrap().read_all().unwrap(),
        b"new"
    );

    sealing.set_enabled(true);
    write_sync(dir, name, b"newer", &sealing).unwrap();
    assert_eq!(
        names(&media),
        vec![name.keyed(sealing.keys().unwrap()).unwrap()]
    );
    assert_eq!(
        open_sync(dir, name, &sealing).unwrap().read_all().unwrap(),
        b"newer"
    );
}

#[test]
fn a_plain_upload_that_starts_with_the_blob_magic_is_still_plain() {
    let media = Media::for_tests();
    let dir = &media.attachments_dir;
    let mut tricky = MAGIC.to_vec();
    tricky.extend_from_slice(&[0u8; 100]);
    write_sync(dir, BlobName::content(SHA), &tricky, &sealing(false)).unwrap();
    assert_eq!(
        open_sync(dir, BlobName::content(SHA), &sealing(false))
            .unwrap()
            .read_all()
            .unwrap(),
        tricky
    );
}

#[test]
fn without_keys_only_the_plain_name_exists() {
    let media = Media::for_tests();
    let dir = &media.attachments_dir;
    let none = Sealing::default();
    none.set_enabled(true);
    assert!(!none.enabled());
    write_sync(dir, BlobName::content(SHA), b"x", &none).unwrap();
    assert_eq!(names(&media), vec![SHA.to_owned()]);
}

#[test]
fn remove_takes_both_formats_and_a_missing_blob_is_not_found() {
    let media = Media::for_tests();
    let dir = &media.attachments_dir;
    let sealing = sealing(false);
    let name = BlobName::Content {
        sha256_hex: SHA,
        suffix: ".orig",
    };
    write_sync(dir, name, b"plain", &sealing).unwrap();
    sealing.set_enabled(true);
    let keyed = name.keyed(sealing.keys().unwrap()).unwrap();
    std::fs::write(
        dir.join(&keyed),
        sealed_blob::seal(sealing.keys().unwrap(), b"plain"),
    )
    .unwrap();
    remove_sync(dir, name, &sealing).unwrap();
    assert!(names(&media).is_empty());
    assert_eq!(
        open_sync(dir, name, &sealing).err().unwrap().kind(),
        io::ErrorKind::NotFound
    );
    remove_sync(dir, name, &sealing).unwrap();
}

#[test]
fn keyed_names_keep_the_suffix_and_never_reveal_the_hash() {
    let keys = BlobKeys::derive(&DataKey::from_bytes([7u8; 32]));
    let keyed = BlobName::Content {
        sha256_hex: SHA,
        suffix: ".orig",
    }
    .keyed(&keys)
    .unwrap();
    assert!(keyed.ends_with(".orig") && !keyed.contains(SHA));
    assert_eq!(BlobName::content("not-hex").keyed(&keys), None);
    assert_eq!(
        BlobName::Named("banner-u1").keyed(&keys).as_deref(),
        Some("banner-u1.sealed")
    );
}

#[tokio::test]
async fn the_async_helpers_round_trip() {
    let media = Media::for_tests();
    let dir = media.attachments_dir.clone();
    let sealing = sealing(true);
    let name = OwnedName::content(SHA, "");
    write(
        dir.clone(),
        name.clone(),
        b"async".to_vec(),
        sealing.clone(),
    )
    .await
    .unwrap();
    assert_eq!(
        read(dir.clone(), name.clone(), sealing.clone())
            .await
            .unwrap(),
        b"async"
    );
    assert_eq!(
        open(dir.clone(), name.clone(), sealing.clone())
            .await
            .unwrap()
            .len(),
        5
    );
    remove(dir.clone(), name.clone(), sealing.clone())
        .await
        .unwrap();
    assert!(read(dir, name, sealing).await.is_err());
}
