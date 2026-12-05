// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use crate::media::Media;
use image::ExtendedColorType;
use image::codecs::jpeg::JpegEncoder;

fn nowhere() -> BlobRef {
    BlobRef::new(
        PathBuf::from("x"),
        OwnedName::named("x"),
        Sealing::default(),
    )
}

fn big_jpeg() -> Vec<u8> {
    let img = image::RgbImage::from_fn(1600, 1200, |x, y| {
        image::Rgb([(x ^ y) as u8, (x * 3) as u8, (y * 7) as u8])
    });
    let mut out = Vec::new();
    JpegEncoder::new_with_quality(&mut out, 95)
        .encode(img.as_raw(), 1600, 1200, ExtendedColorType::Rgb8)
        .unwrap();
    out
}

#[tokio::test]
async fn a_cancelled_request_keeps_the_gate_until_its_decode_finishes() {
    let previews = Previews::new(
        std::env::temp_dir().join(format!("slimm-preview-{}", uuid::Uuid::now_v7())),
        MemoryBudget::for_limit(None),
    );
    std::fs::create_dir_all(&previews.dir).unwrap();
    let (started_tx, started_rx) = std::sync::mpsc::channel();
    let (release_tx, release_rx) = std::sync::mpsc::channel::<()>();

    let first = previews.clone();
    let request = tokio::spawn(async move {
        first
            .resolve_with("aa", &nowhere(), 320, Variant::Preview, move |_, _| {
                started_tx.send(()).unwrap();
                release_rx.recv().unwrap();
                Ok(None)
            })
            .await
    });
    tokio::task::spawn_blocking(move || started_rx.recv().unwrap())
        .await
        .unwrap();
    request.abort();
    let _ = request.await;

    assert_eq!(
        previews.gate.available_permits(),
        0,
        "the decode still holds the gate"
    );
    release_tx.send(()).unwrap();
    let _free = tokio::time::timeout(std::time::Duration::from_secs(5), previews.gate.acquire())
        .await
        .expect("the gate frees once the decode ends")
        .unwrap();
    std::fs::remove_dir_all(&previews.dir).unwrap();
}

#[tokio::test]
async fn a_decoder_panic_answers_the_original_and_is_not_decoded_again() {
    crate::http::panic_guard::install_hook();
    let previews = Previews::new(
        std::env::temp_dir().join(format!("slimm-preview-{}", uuid::Uuid::now_v7())),
        MemoryBudget::for_limit(None),
    );
    std::fs::create_dir_all(&previews.dir).unwrap();
    let derive = |_: &BlobRef, _| -> io::Result<Option<Vec<u8>>> { panic!("decoder bug") };

    let first = previews
        .resolve_with("ee", &nowhere(), 320, Variant::Preview, derive)
        .await
        .unwrap();
    let again = previews
        .resolve_with("ee", &nowhere(), 320, Variant::Preview, |_, _| {
            Err(io::Error::other("decoded a second time"))
        })
        .await
        .unwrap();

    assert!(matches!(first, Preview::Original));
    assert!(matches!(again, Preview::Original));
    std::fs::remove_dir_all(&previews.dir).unwrap();
}

#[tokio::test]
async fn a_busy_budget_does_not_stall_the_requests_queued_on_the_gate() {
    let media = Media::for_tests();
    let hex = "cd".repeat(32);
    media.write_attachment(&hex, big_jpeg()).await.unwrap();
    let budget = MemoryBudget::new(32 << 20, Duration::from_secs(30));
    let _compressing = budget.admit(32 << 20).await.unwrap();
    let mut previews = Previews::new(media.previews().dir.clone(), budget);
    previews.admit_wait = Duration::from_millis(50);

    let requests: Vec<_> = (0..3)
        .map(|bucket| {
            let previews = previews.clone();
            let original = media.attachment_blob(&hex);
            let hex = hex.clone();
            tokio::spawn(async move {
                let derive = |_: &BlobRef, _| Err(io::Error::other("decoded without room"));
                previews
                    .resolve_with(&hex, &original, BUCKETS[bucket], Variant::Preview, derive)
                    .await
            })
        })
        .collect();

    for request in requests {
        let resolved = tokio::time::timeout(Duration::from_secs(5), request)
            .await
            .expect("a request is not held behind the budget's own wait")
            .unwrap()
            .unwrap();
        assert!(matches!(resolved, Preview::Deferred));
    }
    assert!(
        previews.files().await.unwrap().is_empty(),
        "a refusal is not remembered as the answer"
    );
}

#[tokio::test]
async fn a_picture_that_can_never_fit_the_budget_resolves_to_the_original() {
    let media = Media::for_tests();
    let hex = "cf".repeat(32);
    media.write_attachment(&hex, big_jpeg()).await.unwrap();
    let budget = MemoryBudget::new(1 << 20, Duration::from_secs(30));
    let previews = Previews::new(media.previews().dir.clone(), budget);

    let derive = |_: &BlobRef, _| Err(io::Error::other("decoded without room"));
    let resolved = previews
        .resolve_with(
            &hex,
            &media.attachment_blob(&hex),
            320,
            Variant::Preview,
            derive,
        )
        .await
        .unwrap();

    assert!(matches!(resolved, Preview::Original), "{resolved:?}");
}

#[test]
fn widths_round_up_to_a_bucket_and_cap_at_the_largest() {
    assert_eq!(bucket_for(1), 320);
    assert_eq!(bucket_for(321), 640);
    assert_eq!(bucket_for(641), 1280);
    assert_eq!(bucket_for(u32::MAX), 1280);
}

#[tokio::test]
async fn deleting_an_attachment_removes_its_previews() {
    let media = Media::for_tests();
    let hex = "ab".repeat(32);
    media.write_attachment(&hex, big_jpeg()).await.unwrap();
    let resolved = media
        .previews()
        .resolve(&hex, &media.attachment_blob(&hex), 640, Variant::Preview)
        .await
        .unwrap();
    assert!(matches!(resolved, Preview::Derived(_)));
    assert_eq!(media.previews().files().await.unwrap().len(), 1);

    media.delete_attachment(&hex).await.unwrap();

    assert!(media.previews().files().await.unwrap().is_empty());
}

#[tokio::test]
async fn deleting_previews_names_the_files_instead_of_listing_the_directory() {
    let media = Media::for_tests();
    let hex = "ab".repeat(32);
    let dir = media.previews().dir.clone();
    let decoy = dir.join(format!("{hex}.unlisted"));
    std::fs::write(&decoy, b"x").unwrap();
    std::fs::write(dir.join(format!("{hex}.320")), b"x").unwrap();
    std::fs::write(dir.join(format!("{hex}.still.1280")), b"x").unwrap();

    media.previews().delete(&hex).await.unwrap();

    assert_eq!(media.previews().files().await.unwrap().len(), 1);
    assert!(
        decoy.exists(),
        "a name no variant produces is not scanned for"
    );
}

#[test]
fn a_file_renamed_away_between_listing_and_reading_it_is_left_out() {
    let media = Media::for_tests();
    let dir = media.previews().dir.clone();
    let temp = dir.join(".tmp-being-written");
    std::fs::write(&temp, b"x").unwrap();
    std::fs::write(dir.join(format!("{}.320", "ab".repeat(32))), b"x").unwrap();
    let listed: Vec<_> = std::fs::read_dir(&dir).unwrap().collect();

    std::fs::rename(&temp, dir.join(format!("{}.640", "ab".repeat(32)))).unwrap();

    let names: Vec<String> = written_times(listed.into_iter())
        .expect("a vanished temp file does not fail the listing")
        .into_iter()
        .map(|(name, _)| name)
        .collect();
    assert_eq!(names, [format!("{}.320", "ab".repeat(32))]);
}
