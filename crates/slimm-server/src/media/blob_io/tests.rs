// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use std::io::{Read, Seek, SeekFrom};

use tokio::io::{AsyncReadExt, AsyncSeekExt};

use super::*;
use crate::data_key::DataKey;
use crate::media::Media;
use crate::media::sealed_blob::seal;

fn keys() -> BlobKeys {
    BlobKeys::derive(&DataKey::from_bytes([7u8; 32]))
}

fn bytes(len: usize) -> Vec<u8> {
    (0..len).map(|i| (i * 31 % 251) as u8).collect()
}

/// Writes `plain` sealed into a fresh media root; the handle keeps the root alive.
fn sealed_file(plain: &[u8]) -> (Media, File) {
    let media = Media::for_tests();
    let path = media.attachments_dir.join("blob");
    std::fs::write(&path, seal(&keys(), plain)).unwrap();
    let file = File::open(&path).unwrap();
    (media, file)
}

#[test]
fn a_sealed_blob_reads_back_whole_at_every_size() {
    for len in [0, 1, CHUNK_BYTES, CHUNK_BYTES + 1, 3 * CHUNK_BYTES - 7] {
        let plain = bytes(len);
        let (_media, file) = sealed_file(&plain);
        let blob = BlobFile::sealed(file, &keys()).unwrap();
        assert_eq!(blob.len(), len as u64);
        assert_eq!(blob.read_all().unwrap(), plain, "len {len}");
    }
}

#[test]
fn a_seek_lands_on_the_plaintext_offset_across_chunk_edges() {
    let plain = bytes(3 * CHUNK_BYTES + 100);
    let (_media, file) = sealed_file(&plain);
    let mut blob = BlobFile::sealed(file, &keys()).unwrap();
    for start in [0, CHUNK_BYTES - 3, 2 * CHUNK_BYTES, 3 * CHUNK_BYTES + 99] {
        blob.seek(SeekFrom::Start(start as u64)).unwrap();
        let mut out = vec![0u8; 10];
        let n = blob.read(&mut out).unwrap();
        assert!(n > 0);
        assert_eq!(out[..n], plain[start..start + n], "start {start}");
    }
    assert_eq!(
        blob.seek(SeekFrom::End(-1)).unwrap(),
        plain.len() as u64 - 1
    );
    assert!(blob.seek(SeekFrom::Current(-(plain.len() as i64))).is_err());
}

#[test]
fn reading_past_the_end_gives_nothing() {
    let (_media, file) = sealed_file(&bytes(100));
    let mut blob = BlobFile::sealed(file, &keys()).unwrap();
    blob.seek(SeekFrom::Start(500)).unwrap();
    assert_eq!(blob.read(&mut [0u8; 8]).unwrap(), 0);
}

#[test]
fn a_truncated_or_foreign_blob_never_reads_back() {
    let mut sealed = seal(&keys(), &bytes(2 * CHUNK_BYTES));
    sealed.truncate(sealed.len() - 1);
    let media = Media::for_tests();
    let path = media.attachments_dir.join("cut");
    std::fs::write(&path, &sealed).unwrap();
    let err = BlobFile::sealed(File::open(&path).unwrap(), &keys())
        .and_then(BlobFile::read_all)
        .unwrap_err();
    assert_eq!(err.kind(), io::ErrorKind::InvalidData);

    std::fs::write(&path, bytes(10)).unwrap();
    assert!(BlobFile::sealed(File::open(&path).unwrap(), &keys()).is_err());
}

#[test]
fn a_flipped_byte_fails_the_read_that_reaches_it() {
    let mut sealed = seal(&keys(), &bytes(2 * CHUNK_BYTES + 10));
    let at = chunk_offset(1) as usize + 5;
    sealed[at] ^= 1;
    let media = Media::for_tests();
    let path = media.attachments_dir.join("flipped");
    std::fs::write(&path, &sealed).unwrap();
    let mut blob = BlobFile::sealed(File::open(&path).unwrap(), &keys()).unwrap();
    let mut first = vec![0u8; CHUNK_BYTES];
    blob.read_exact(&mut first).unwrap();
    assert_eq!(
        blob.read(&mut [0u8; 4]).unwrap_err().kind(),
        io::ErrorKind::InvalidData
    );
}

#[tokio::test]
async fn the_async_reader_serves_a_range_that_spans_chunks() {
    let plain = bytes(4 * CHUNK_BYTES + 3);
    let (_media, file) = sealed_file(&plain);
    let mut blob = AsyncBlob::sealed(file, &keys()).unwrap();
    assert_eq!(blob.len(), plain.len() as u64);
    let start = CHUNK_BYTES as u64 - 10;
    blob.seek(SeekFrom::Start(start)).await.unwrap();
    let mut out = Vec::new();
    (&mut blob)
        .take(2 * CHUNK_BYTES as u64)
        .read_to_end(&mut out)
        .await
        .unwrap();
    assert_eq!(out, plain[start as usize..start as usize + 2 * CHUNK_BYTES]);

    blob.seek(SeekFrom::Start(0)).await.unwrap();
    let mut whole = Vec::new();
    blob.read_to_end(&mut whole).await.unwrap();
    assert_eq!(whole, plain);
}

#[tokio::test]
async fn the_async_reader_passes_a_plain_file_through() {
    let media = Media::for_tests();
    let path = media.attachments_dir.join("plain");
    std::fs::write(&path, b"plain bytes").unwrap();
    let mut blob = AsyncBlob::plain(File::open(&path).unwrap()).unwrap();
    assert_eq!(blob.len(), 11);
    blob.seek(SeekFrom::Start(6)).await.unwrap();
    let mut out = String::new();
    blob.read_to_string(&mut out).await.unwrap();
    assert_eq!(out, "bytes");
}
