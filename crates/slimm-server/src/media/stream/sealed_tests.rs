// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use futures_util::stream;

use std::io;
use std::path::Path;

use futures_util::Stream;

use super::{BlobKeys, Sealing, StreamError};
use crate::data_key::DataKey;
use crate::media::Media;

fn sealed_media() -> Media {
    let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([9u8; 32])));
    sealing.set_enabled(true);
    Media::for_tests().with_sealing(sealing)
}

/// Distinct enough that any 32-byte window found on disk can only be a plaintext leak.
fn upload_bytes() -> Vec<u8> {
    (0..200_000u32)
        .flat_map(|i| i.wrapping_mul(2_654_435_761).to_le_bytes())
        .collect()
}

fn pieces(bytes: &[u8]) -> impl Stream<Item = Result<Vec<u8>, io::Error>> {
    let parts: Vec<_> = bytes.chunks(10_007).map(|c| Ok(c.to_vec())).collect();
    stream::iter(parts)
}

/// Every file under the media root, so a plaintext copy anywhere is caught.
fn every_file(root: &Path) -> Vec<Vec<u8>> {
    let mut found = Vec::new();
    for entry in std::fs::read_dir(root).unwrap() {
        let path = entry.unwrap().path();
        if path.is_dir() {
            found.extend(every_file(&path));
        } else {
            found.push(std::fs::read(path).unwrap());
        }
    }
    found
}

fn assert_no_plaintext(media: &Media, plain: &[u8]) {
    let root = media.attachments_dir.parent().unwrap();
    let probes: Vec<&[u8]> = plain.chunks(32).step_by(97).collect();
    for file in every_file(root) {
        for probe in &probes {
            assert!(
                !file.windows(probe.len()).any(|w| w == *probe),
                "a plaintext window reached the disk"
            );
        }
    }
}

#[tokio::test]
async fn a_sealed_upload_never_writes_plaintext_and_reads_back_whole() {
    let media = sealed_media();
    let plain = upload_bytes();
    let pending = media
        .stream_attachment(pieces(&plain), u64::MAX)
        .await
        .unwrap();
    assert_no_plaintext(&media, &plain);
    assert_eq!(pending.received().read().await.unwrap(), plain);
    let hex = pending.hex_id().to_owned();
    pending.commit().await.unwrap();

    assert_no_plaintext(&media, &plain);
    let names: Vec<String> = std::fs::read_dir(&media.attachments_dir)
        .unwrap()
        .map(|e| e.unwrap().file_name().into_string().unwrap())
        .collect();
    assert_eq!(names, vec![media.sealed_name(&hex).unwrap()]);
    assert_eq!(media.read_attachment(&hex).await.unwrap(), plain);
}

#[tokio::test]
async fn an_abandoned_or_refused_sealed_upload_leaves_nothing() {
    let media = sealed_media();
    let plain = upload_bytes();
    let pending = media
        .stream_attachment(pieces(&plain), u64::MAX)
        .await
        .unwrap();
    pending.abandon().await.unwrap();
    let refused = media.stream_attachment(pieces(&plain), 1000).await;
    assert!(matches!(refused, Err(StreamError::TooLarge)));
    assert!(every_file(media.attachments_dir.parent().unwrap()).is_empty());
}

#[tokio::test]
async fn a_sealed_original_lands_beside_its_attachment_under_a_keyed_name() {
    let media = sealed_media();
    let plain = upload_bytes();
    let pending = media
        .stream_attachment(pieces(&plain), u64::MAX)
        .await
        .unwrap();
    let compressed = "ef".repeat(32);
    pending
        .prepare_as_original_of(&compressed)
        .await
        .unwrap()
        .commit()
        .await
        .unwrap();

    assert_no_plaintext(&media, &plain);
    let (mut original, len) = media.open_original(&compressed).await.unwrap();
    assert_eq!(len, plain.len() as u64);
    let mut read = Vec::new();
    tokio::io::AsyncReadExt::read_to_end(&mut original, &mut read)
        .await
        .unwrap();
    assert_eq!(read, plain);
}

#[tokio::test]
async fn sealing_an_identical_upload_replaces_the_plain_copy() {
    let media = sealed_media();
    let plain = upload_bytes();
    media.sealing().set_enabled(false);
    let first = media
        .stream_attachment(pieces(&plain), u64::MAX)
        .await
        .unwrap();
    let hex = first.hex_id().to_owned();
    first.commit().await.unwrap();
    media.sealing().set_enabled(true);
    let second = media
        .stream_attachment(pieces(&plain), u64::MAX)
        .await
        .unwrap();
    second.commit().await.unwrap();

    assert_no_plaintext(&media, &plain);
    assert_eq!(media.read_attachment(&hex).await.unwrap(), plain);
}

/// Review finding 3: a kept original's name is shared, so with sealing on a later upload must
/// not replace a plain original stored before sealing.
#[tokio::test]
async fn a_sealed_original_never_replaces_a_plain_one_already_kept() {
    let media = sealed_media();
    let compressed = "ab".repeat(32);
    let kept = media.attachments_dir.join(format!(
        "{compressed}{}",
        crate::media::originals::ORIGINAL_SUFFIX
    ));
    std::fs::write(&kept, b"first original").unwrap();
    let pending = media
        .stream_attachment(pieces(&upload_bytes()), u64::MAX)
        .await
        .unwrap();
    pending
        .prepare_as_original_of(&compressed)
        .await
        .unwrap()
        .commit()
        .await
        .unwrap();

    assert_eq!(std::fs::read(&kept).unwrap(), b"first original");
    let (_, len) = media.open_original(&compressed).await.unwrap();
    assert_eq!(len, 14);
    assert_eq!(
        std::fs::read_dir(&media.attachments_dir).unwrap().count(),
        1
    );
}
