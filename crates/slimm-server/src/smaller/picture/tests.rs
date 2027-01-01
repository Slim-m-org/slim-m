// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0

use image::{ExtendedColorType, ImageEncoder};

use super::*;
use crate::media::MemoryBudget;

const MIB: u64 = 1024 * 1024;

/// A noisy picture as a PNG, which shrinks to a JPEG.
fn png(width: u32, height: u32) -> Vec<u8> {
    let mut state = 7_u32;
    let mut noise = || {
        state = state.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
        (state >> 24) as u8
    };
    let pixels: Vec<u8> = (0..width * height * 3).map(|_| noise()).collect();
    let mut out = Vec::new();
    image::codecs::png::PngEncoder::new(&mut out)
        .write_image(&pixels, width, height, ExtendedColorType::Rgb8)
        .unwrap();
    out
}

async fn stored(media: &Media, bytes: &[u8]) -> BlobRef {
    let hex = "ab".repeat(32);
    media.write_attachment(&hex, bytes.to_vec()).await.unwrap();
    media.attachment_blob(&hex)
}

fn with_budget(bytes: u64) -> Media {
    let budget = MemoryBudget::new(bytes, Duration::from_millis(50));
    Media::for_tests().with_memory_budget(budget)
}

async fn look(media: &Media, bytes: &[u8]) -> Looked<Smaller> {
    let blob = stored(media, bytes).await;
    let size = bytes.len() as u64;
    let looked = look_at(
        media,
        Source::Stored(blob),
        size,
        Metadata::Keep,
        Room::InLine,
    );
    looked.await.unwrap()
}

#[tokio::test]
async fn the_smaller_file_is_on_disk_and_described_by_its_row() {
    let media = Media::for_tests();
    let source = png(200, 100);
    let Looked::Smaller(small) = look(&media, &source).await else {
        panic!("a noisy png gets smaller");
    };
    let bytes = small.file.received().read().await.unwrap();
    assert_eq!(small.row.content_type, "image/jpeg");
    assert_eq!(small.row.size, bytes.len() as i64);
    assert!(bytes.len() * 10 <= source.len() * 9);
    let decoded = image::load_from_memory(&bytes).unwrap();
    assert_eq!((decoded.width(), decoded.height()), (200, 100));
}

#[tokio::test]
async fn a_picture_that_never_fits_is_told_from_one_that_does_not_fit_now() {
    let source = png(200, 100);
    let media = with_budget(20 * MIB);
    assert!(matches!(look(&media, &source).await, Looked::TooLarge));
    let media = with_budget(40 * MIB);
    let held = media.admit_memory(30 * MIB).await.unwrap();
    assert!(matches!(look(&media, &source).await, Looked::Busy));
    drop(held);
    assert!(matches!(look(&media, &source).await, Looked::Smaller(_)));
}

#[tokio::test]
async fn what_is_no_picture_or_a_broken_one_stays() {
    let media = Media::for_tests();
    let whole = png(200, 100);
    for bytes in [b"plain words".as_slice(), b"", &whole[..whole.len() / 2]] {
        assert!(matches!(look(&media, bytes).await, Looked::Stays));
    }
}

#[tokio::test]
async fn trying_out_leaves_no_file_behind() {
    let media = Media::for_tests();
    let source = png(200, 100);
    let blob = stored(&media, &source).await;
    let blob = Source::Stored(blob);
    let tried = try_out(&media, blob, source.len() as u64, Metadata::Keep).await;
    let Looked::Smaller(size) = tried.unwrap() else {
        panic!("a noisy png gets smaller");
    };
    assert!(size > 0 && size < source.len());
    assert_eq!(std::fs::read_dir(media.volume_dir()).unwrap().count(), 1);
}
