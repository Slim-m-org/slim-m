// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tests of streaming an upload to disk: hashing, the ceiling, commit and abandon.

use super::*;
use crate::media::Media;
use futures_util::stream;

fn chunks(parts: &[&[u8]]) -> impl Stream<Item = Result<Vec<u8>, io::Error>> {
    let owned: Vec<Result<Vec<u8>, io::Error>> = parts.iter().map(|p| Ok(p.to_vec())).collect();
    stream::iter(owned)
}

/// The id is the sha256 of the whole content regardless of how the stream
/// was chunked, the size is the byte total, and the prefix is captured for
/// sniffing. Mutating the hasher to fold only the first chunk, or the size
/// to count one chunk, turns this red.
#[tokio::test]
async fn a_stream_hashes_and_sizes_the_whole_body() {
    let media = Media::for_tests();
    let whole = b"the quick brown fox".to_vec();
    let expected = to_hex(&Sha256::digest(&whole));

    let pending = media
        .stream_attachment(chunks(&[b"the quick ", b"brown fox"]), 1024)
        .await
        .expect("stream succeeds");

    assert_eq!(pending.hex_id(), expected, "id is the content sha256");
    assert_eq!(pending.size(), whole.len() as u64, "size is the byte total");
    assert_eq!(
        pending.sniff_prefix(),
        &whole[..],
        "prefix captured for sniff"
    );
}

/// A prefix is capped at [`SNIFF_PREFIX_BYTES`] even across many chunks, so
/// a large upload does not buffer itself into the sniff prefix.
#[tokio::test]
async fn the_sniff_prefix_is_bounded() {
    let media = Media::for_tests();
    let big = vec![b'a'; SNIFF_PREFIX_BYTES * 4];

    let pending = media
        .stream_attachment(chunks(&[&big]), (big.len() as u64) + 1)
        .await
        .expect("stream succeeds");

    assert_eq!(pending.sniff_prefix().len(), SNIFF_PREFIX_BYTES);
}

/// Committing places the bytes at the content path; a second commit of the
/// same content dedups to one stored copy rather than a second file.
/// Removing the `final_path.exists()` guard makes the second commit leave a
/// stray temp file, which this counts.
#[tokio::test]
async fn commit_stores_once_and_dedups_identical_content() {
    let media = Media::for_tests();
    let content: &[u8] = b"content-addressed bytes";

    let first = media
        .stream_attachment(chunks(&[content]), 1024)
        .await
        .unwrap();
    let hex = first.hex_id().to_owned();
    first.commit().await.unwrap();
    assert_eq!(
        media.read_attachment(&hex).await.unwrap(),
        content,
        "the bytes are readable at their content id"
    );

    let second = media
        .stream_attachment(chunks(&[content]), 1024)
        .await
        .unwrap();
    assert_eq!(second.hex_id(), hex, "identical content, identical id");
    second.commit().await.unwrap();

    let dir = &media.attachments_dir;
    let entries: Vec<_> = std::fs::read_dir(dir)
        .unwrap()
        .map(|e| e.unwrap().file_name())
        .collect();
    assert_eq!(
        entries,
        vec![std::ffi::OsString::from(&hex)],
        "one file, no temp"
    );
}

/// A power loss can leave the content name over a short file. Committing
/// the same bytes again must repair it, not dedupe onto the torn copy.
#[tokio::test]
async fn commit_replaces_a_torn_copy_stored_at_the_content_name() {
    let media = Media::for_tests();
    let content: &[u8] = b"content-addressed bytes";
    let pending = media
        .stream_attachment(chunks(&[content]), 1024)
        .await
        .unwrap();
    let hex = pending.hex_id().to_owned();
    std::fs::write(media.attachments_dir.join(&hex), &content[..5]).unwrap();

    pending.commit().await.unwrap();

    assert_eq!(media.read_attachment(&hex).await.unwrap(), content);
}

/// A kept original's name is shared by every upload that compresses to the
/// same attachment, so the first one stays.
#[tokio::test]
async fn an_original_keeps_the_file_already_stored_at_its_shared_name() {
    let media = Media::for_tests();
    let kept = media.attachments_dir.join(format!(
        "{}{}",
        "ef".repeat(32),
        super::super::originals::ORIGINAL_SUFFIX
    ));
    std::fs::write(&kept, b"first original").unwrap();
    let pending = media
        .stream_attachment(chunks(&[b"second"]), 1024)
        .await
        .unwrap();

    pending
        .prepare_as_original_of(&"ef".repeat(32))
        .await
        .unwrap()
        .commit()
        .await
        .unwrap();

    assert_eq!(std::fs::read(&kept).unwrap(), b"first original");
    assert_eq!(
        std::fs::read_dir(&media.attachments_dir).unwrap().count(),
        1
    );
}

/// A commit whose rename fails must not orphan the temp file: marking the
/// upload committed before the rename would leave the `Drop` backstop
/// nothing to clean up, and the failed-to-place bytes on disk forever.
///
/// The destination directory does not exist, so the commit reaches and
/// fails the actual rename rather than the already-stored dedup shortcut
/// (which only fires when the destination itself already exists).
#[tokio::test]
async fn a_failed_commit_does_not_orphan_the_temp_file() {
    let media = Media::for_tests();
    let temp_path = media.attachments_dir.join(".tmp-failed-commit-test");
    tokio::fs::write(&temp_path, b"unplaceable")
        .await
        .expect("write the temp file the pending upload will point at");
    let pending = PendingAttachment {
        dir: media.attachments_dir.join("no-such-dir"),
        keys: None,
        ledger: BlobLedger::default(),
        temp_path: temp_path.clone(),
        hex_id: "deadbeef".to_string(),
        size: 11,
        sniff_prefix: Vec::new(),
        committed: false,
    };

    let result = pending.commit().await;

    assert!(result.is_err(), "the rename failure surfaces as an error");
    assert!(
        !temp_path.exists(),
        "a failed commit must not leave the temp file behind"
    );
}

/// Abandoning removes the temp file and stores nothing.
#[tokio::test]
async fn abandon_stores_nothing() {
    let media = Media::for_tests();
    let pending = media
        .stream_attachment(chunks(&[b"discard me"]), 1024)
        .await
        .unwrap();
    let hex = pending.hex_id().to_owned();
    pending.abandon().await.unwrap();

    assert!(media.read_attachment(&hex).await.is_err(), "not stored");
    let dir = &media.attachments_dir;
    assert_eq!(std::fs::read_dir(dir).unwrap().count(), 0, "no temp left");
}

/// Dropping a pending upload without commit or abandon still removes its
/// temp file - the backstop for an early return between stream and commit.
#[tokio::test]
async fn dropping_uncommitted_removes_the_temp() {
    let media = Media::for_tests();
    {
        let _pending = media
            .stream_attachment(chunks(&[b"orphan"]), 1024)
            .await
            .unwrap();
    }
    let dir = &media.attachments_dir;
    assert_eq!(
        std::fs::read_dir(dir).unwrap().count(),
        0,
        "drop swept the temp"
    );
}

/// Exceeding `max_bytes` mid-stream is [`StreamError::TooLarge`] and leaves
/// no temp file: the ceiling is enforced by the running count, not after
/// the whole body is buffered.
#[tokio::test]
async fn over_the_ceiling_is_refused_and_leaves_nothing() {
    let media = Media::for_tests();
    let result = media
        .stream_attachment(chunks(&[b"12345", b"67890"]), 8)
        .await;

    assert!(matches!(result, Err(StreamError::TooLarge)));
    let dir = &media.attachments_dir;
    assert_eq!(
        std::fs::read_dir(dir).unwrap().count(),
        0,
        "no temp survives"
    );
}

/// A stream that yields an error is [`StreamError::Body`] and, likewise,
/// leaves nothing behind.
#[tokio::test]
async fn a_severed_stream_is_a_body_error_and_leaves_nothing() {
    let media = Media::for_tests();
    let parts: Vec<Result<Vec<u8>, io::Error>> = vec![
        Ok(b"partial".to_vec()),
        Err(io::Error::other("connection reset")),
    ];
    let result = media.stream_attachment(stream::iter(parts), 1024).await;

    assert!(matches!(result, Err(StreamError::Body)));
    let dir = &media.attachments_dir;
    assert_eq!(
        std::fs::read_dir(dir).unwrap().count(),
        0,
        "no temp survives"
    );
}
