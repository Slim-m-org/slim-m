// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The one ceiling, a megabyte per image, and no number of emoji.

use sha2::{Digest, Sha256};
use slimm_server::emoji;
use slimm_server::emoji::MAX_IMAGE_BYTES;
use slimm_server::emoji::import::{Outcome, Refusal, import_directory};
use slimm_server::ids::EmojiId;

use crate::emoji_import::fixtures::*;

/// A file over the one megabyte ceiling is refused, and the report says how
/// big it actually was. The ceiling is a documented limit and the only bound
/// on how much an arbitrary directory can be made to read.
#[tokio::test]
async fn a_file_over_the_size_ceiling_is_refused() {
    let (store, _guard) = new_store().await;
    let (media, blob_dir, _mediadir) = media_with_blobs();
    let (dir, _packdir) = pack_dir();

    let oversized = png(&vec![0u8; MAX_IMAGE_BYTES as usize]);
    write(&dir, "huge.png", &oversized);
    write(&dir, "my_wave.png", &png(b"wave"));

    let report = import_directory(&store, &media, &dir)
        .await
        .expect("import");

    assert_eq!(
        outcomes(&report),
        vec![
            (
                "huge.png".to_owned(),
                Outcome::Refused {
                    reason: Refusal::TooLarge {
                        bytes: oversized.len() as u64
                    }
                }
            ),
            (
                "my_wave.png".to_owned(),
                Outcome::Imported {
                    name: "my_wave".to_owned()
                }
            ),
        ]
    );
    assert_eq!(
        stored(&store, &blob_dir, &oversized).await,
        (false, false),
        "nothing over the ceiling reaches storage"
    );
    assert_eq!(blobs(&blob_dir).len(), 1, "only the one that fit");
}

/// The size is taken from the directory entry, before the file is opened, so
/// an enormous file is refused without being pulled into memory first. Its
/// name is unusable too: with the on-disk check gone the name is what the
/// import would reach first, and it would say so.
#[tokio::test]
async fn the_size_is_read_from_disk_rather_than_from_the_bytes() {
    let (store, _guard) = new_store().await;
    let (media, _mediadir) = media_for_test();
    let (dir, _packdir) = pack_dir();

    let oversized = png(&vec![0u8; MAX_IMAGE_BYTES as usize]);
    write(&dir, "!!!.png", &oversized);

    let report = import_directory(&store, &media, &dir)
        .await
        .expect("import");

    assert_eq!(
        outcomes(&report),
        vec![(
            "!!!.png".to_owned(),
            Outcome::Refused {
                reason: Refusal::TooLarge {
                    bytes: oversized.len() as u64
                }
            }
        )]
    );
}

/// The same ceiling holds for whatever calls [`emoji::add_emoji`] without
/// going through the import at all, which is the HTTP upload.
#[tokio::test]
async fn add_emoji_refuses_bytes_over_the_ceiling_on_its_own() {
    let (store, _guard) = new_store().await;
    let (media, blob_dir, _mediadir) = media_with_blobs();

    let oversized = png(&vec![0u8; MAX_IMAGE_BYTES as usize]);
    let err = emoji::add_emoji(&store, &media, "huge", oversized.clone(), None)
        .await
        .expect_err("over the ceiling");

    assert!(
        matches!(err, emoji::AddError::TooLarge),
        "expected TooLarge, got {err:?}"
    );
    assert_eq!(stored(&store, &blob_dir, &oversized).await, (false, false));
}

/// A pack that takes a Space past 500 emoji comes in whole.
#[tokio::test]
async fn an_import_is_not_stopped_by_how_many_emoji_there_are() {
    let (store, _guard) = new_store().await;
    let (media, _blob_dir, _mediadir) = media_with_blobs();

    let seed = png(b"seed");
    let sha = Sha256::digest(&seed).to_vec();
    store
        .store_attachment(&sha, seed.len() as i64, "image/png", "seed.img", None)
        .await
        .expect("seed the attachment row");
    for index in 0..500 {
        let name = format!("seed{index}");
        store
            .create_custom_emoji(EmojiId::generate(), &name, &sha, None)
            .await
            .expect("seed")
            .expect("accepted");
    }

    let (dir, _packdir) = pack_dir();
    write(&dir, "aa.png", &png(b"a"));
    write(&dir, "bb.png", &png(b"b"));

    let report = import_directory(&store, &media, &dir)
        .await
        .expect("import");

    assert!(report.is_clean(), "{report}");
    assert_eq!(store.list_custom_emoji().await.expect("list").len(), 502);
}

/// The admin's limit stops the additions, not the run, and each file left out is named.
#[tokio::test]
async fn an_import_adds_what_fits_under_the_limit_and_goes_on() {
    let (store, _guard) = new_store().await;
    let (media, _blob_dir, _mediadir) = media_with_blobs();
    let (dir, _packdir) = pack_dir();
    write(&dir, "aa.png", &png(b"a"));
    write(&dir, "bb.png", &png(b"b"));
    write(&dir, "cc.png", &png(b"c"));
    store
        .set_custom_emoji_limit(1)
        .await
        .expect("set the limit");

    let report = import_directory(&store, &media, &dir)
        .await
        .expect("import");

    let kinds: Vec<_> = outcomes(&report).into_iter().map(|(_, o)| o).collect();
    assert_eq!(
        kinds,
        vec![
            Outcome::Imported {
                name: "aa".to_owned()
            },
            Outcome::AtCapacity,
            Outcome::AtCapacity,
        ]
    );
    assert!(report.to_string().contains("2 over the limit"), "{report}");
}
