// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;
use crate::data_key::DataKey;
use crate::media::Media;
use crate::media::sealed_blob::open;

fn keys() -> Arc<BlobKeys> {
    Arc::new(BlobKeys::derive(&DataKey::from_bytes([6u8; 32])))
}

fn bytes(len: usize) -> Vec<u8> {
    (0..len as u32)
        .flat_map(|i| i.wrapping_mul(2_654_435_761).to_le_bytes())
        .take(len)
        .collect()
}

/// A fresh session directory; the media handle keeps it alive.
fn session() -> (Media, PathBuf) {
    let media = Media::for_tests();
    let dir = media.attachments_dir.join("session");
    fs::create_dir_all(&dir).unwrap();
    create(&dir).unwrap();
    (media, dir)
}

fn append(dir: &Path, part: &[u8]) {
    let mut appender = Appender::open(dir, keys()).unwrap();
    for piece in part.chunks(7_001) {
        appender.push(piece).unwrap();
    }
    appender.save().unwrap();
}

fn finished(dir: &Path) -> Vec<u8> {
    let path = finalize(dir, &keys()).unwrap();
    open(&keys(), &fs::read(path).unwrap()).unwrap()
}

fn files(dir: &Path) -> Vec<Vec<u8>> {
    fs::read_dir(dir)
        .unwrap()
        .map(|entry| fs::read(entry.unwrap().path()).unwrap())
        .collect()
}

#[test]
fn parts_cut_mid_chunk_resume_at_the_exact_offset_and_finish_whole() {
    for len in [
        0,
        1,
        CHUNK_BYTES,
        CHUNK_BYTES + 1,
        3 * CHUNK_BYTES,
        3 * CHUNK_BYTES + 77,
    ] {
        let (_media, dir) = session();
        let plain = bytes(len);
        let mut at: usize = 0;
        for cut in [
            CHUNK_BYTES / 3,
            CHUNK_BYTES + 5,
            CHUNK_BYTES - 1,
            usize::MAX,
        ] {
            let end = at.saturating_add(cut).min(len);
            append(&dir, &plain[at..end]);
            at = end;
            assert_eq!(held(&dir).unwrap(), at as u64, "len {len}");
        }
        assert_eq!(finished(&dir), plain, "len {len}");
        assert_eq!(held(&dir).unwrap(), len as u64);
    }
}

#[test]
fn no_plaintext_window_is_ever_on_disk() {
    let (_media, dir) = session();
    let plain = bytes(2 * CHUNK_BYTES + 300);
    let probes: Vec<&[u8]> = plain.chunks(32).step_by(41).collect();
    let check = || {
        for file in files(&dir) {
            for probe in &probes {
                assert!(!file.windows(32).any(|w| w == *probe));
            }
        }
    };
    append(&dir, &plain[..CHUNK_BYTES + 10]);
    check();
    append(&dir, &plain[CHUNK_BYTES + 10..]);
    check();
    finished(&dir);
    check();
}

#[test]
fn a_torn_chunk_past_the_last_whole_one_is_cut_off() {
    let (_media, dir) = session();
    let plain = bytes(2 * CHUNK_BYTES + 50);
    append(&dir, &plain[..CHUNK_BYTES + 20]);
    let mut data = OpenOptions::new()
        .append(true)
        .open(dir.join(DATA_FILE))
        .unwrap();
    data.write_all(&[0xAB; 999]).unwrap();
    assert_eq!(held(&dir).unwrap(), CHUNK_BYTES as u64 + 20);
    append(&dir, &plain[CHUNK_BYTES + 20..]);
    assert_eq!(finished(&dir), plain);
}

#[test]
fn a_tail_left_behind_by_a_crash_after_its_chunk_was_written_is_ignored() {
    let (_media, dir) = session();
    let plain = bytes(3 * CHUNK_BYTES);
    append(&dir, &plain[..CHUNK_BYTES - 4]);
    let stale = fs::read(dir.join(PENDING_FILE)).unwrap();
    append(&dir, &plain[CHUNK_BYTES - 4..CHUNK_BYTES + 9]);
    fs::write(dir.join(PENDING_FILE), stale).unwrap();

    assert_eq!(held(&dir).unwrap(), CHUNK_BYTES as u64);
    append(&dir, &plain[CHUNK_BYTES..]);
    assert_eq!(finished(&dir), plain);
}

#[test]
fn a_finish_interrupted_before_its_marker_seals_the_same_blob_again() {
    for len in [CHUNK_BYTES + 3, 2 * CHUNK_BYTES] {
        let (_media, dir) = session();
        let plain = bytes(len);
        append(&dir, &plain);
        let pending = fs::read(dir.join(PENDING_FILE)).unwrap();
        let first = fs::read(finalize(&dir, &keys()).unwrap()).unwrap();
        fs::remove_file(dir.join(FINAL_FILE)).unwrap();
        fs::write(dir.join(PENDING_FILE), pending).unwrap();

        assert_eq!(held(&dir).unwrap(), len as u64, "len {len}");
        let again = fs::read(finalize(&dir, &keys()).unwrap()).unwrap();
        assert_eq!(again, first, "len {len}");
        assert_eq!(open(&keys(), &again).unwrap(), plain);
    }
}

#[test]
fn a_tail_from_the_future_is_refused() {
    let (_media, dir) = session();
    append(&dir, &bytes(10));
    let header = fs::read(dir.join(DATA_FILE)).unwrap();
    let salt = salt_of(&header).unwrap();
    fs::write(dir.join(PENDING_FILE), keys().seal_pending(&salt, 5, b"x")).unwrap();
    assert!(Appender::open(&dir, keys()).is_err());
}

mod through_uploads {
    use futures_util::stream;
    use sha2::{Digest, Sha256};

    use super::*;
    use crate::media::Sealing;
    use crate::media::upload_session::{UploadMeta, Uploads};

    fn sealed_media() -> Media {
        let sealing = Sealing::with_keys(BlobKeys::derive(&DataKey::from_bytes([6u8; 32])));
        sealing.set_enabled(true);
        Media::for_tests().with_sealing(sealing)
    }

    fn part(bytes: &[u8]) -> impl Stream<Item = Result<Vec<u8>, io::Error>> {
        let pieces: Vec<_> = bytes.chunks(5_003).map(|c| Ok(c.to_vec())).collect();
        stream::iter(pieces)
    }

    /// The plan's restart test: a part cut mid-chunk, a restart that forgets the running hash,
    /// a resume at the reported offset, and a placed blob with the right sha256.
    #[tokio::test]
    async fn a_restart_mid_upload_resumes_and_places_a_sealed_blob() {
        let media = sealed_media();
        let plain = bytes(3 * CHUNK_BYTES + 1234);
        let meta = UploadMeta {
            user_id: "u".into(),
            filename: "big.bin".into(),
            size: plain.len() as u64,
            created_at: crate::store::now_ms(),
            voice: None,
        };
        let id = media.uploads.create(meta).await.unwrap();
        let cut = CHUNK_BYTES + 4321;
        let failing = stream::iter(vec![
            Ok(plain[..cut].to_vec()),
            Err(io::Error::other("connection dropped")),
        ]);
        assert!(media.uploads.append(id, 0, failing).await.is_err());

        let mut restarted = Uploads::new(
            media.uploads.dir.clone(),
            media.uploads.attachments_dir.clone(),
        );
        restarted.use_sealing(media.sealing().clone());
        let (_, held) = restarted.status(id).await.unwrap().unwrap();
        assert_eq!(held, cut as u64);
        let end = restarted
            .append(id, held, part(&plain[cut..]))
            .await
            .unwrap();
        assert_eq!(end, plain.len() as u64);

        let done = restarted
            .begin_completion(id)
            .await
            .unwrap()
            .finish()
            .await
            .unwrap()
            .unwrap();
        assert_eq!(done.hex_id, crate::media::to_hex(&Sha256::digest(&plain)));
        assert_eq!(restarted.received(id).read().await.unwrap(), plain);
        restarted.place(id, &done.hex_id).await.unwrap();

        assert_eq!(media.read_attachment(&done.hex_id).await.unwrap(), plain);
        let probe = &plain[CHUNK_BYTES..CHUNK_BYTES + 32];
        for file in files(&media.attachments_dir) {
            assert!(!file.windows(32).any(|w| w == probe));
        }
        assert!(files(&media.uploads.dir).is_empty(), "the session is gone");
    }

    /// Review finding 1: a part sent after the session finished must not cut its last chunk,
    /// and placing must never replace a good sealed copy with a cut one.
    #[tokio::test]
    async fn a_part_sent_after_finish_cannot_cut_the_blob_or_the_copy_it_dedupes_onto() {
        let media = sealed_media();
        let plain = bytes(CHUNK_BYTES + 777);
        let good = media
            .stream_attachment(part(&plain), u64::MAX)
            .await
            .unwrap();
        let hex = good.hex_id().to_owned();
        good.commit().await.unwrap();

        let meta = UploadMeta {
            user_id: "u".into(),
            filename: "same.bin".into(),
            size: plain.len() as u64,
            created_at: crate::store::now_ms(),
            voice: None,
        };
        let id = media.uploads.create(meta).await.unwrap();
        media.uploads.append(id, 0, part(&plain)).await.unwrap();
        let done = media
            .uploads
            .begin_completion(id)
            .await
            .unwrap()
            .finish()
            .await
            .unwrap()
            .unwrap();
        let size = plain.len() as u64;
        let late = media.uploads.append(id, size, part(b"")).await;
        assert!(matches!(late, Ok(n) if n == size), "{late:?}");
        assert!(media.uploads.append(id, size, part(b"x")).await.is_err());
        assert_eq!(media.uploads.received(id).read().await.unwrap(), plain);
        media.uploads.place(id, &done.hex_id).await.unwrap();

        assert_eq!(media.read_attachment(&hex).await.unwrap(), plain);
    }

    /// A flipped byte in a stored chunk must stop the complete, not be published under the running hash.
    #[tokio::test]
    async fn a_damaged_session_chunk_makes_finish_fail() {
        let media = sealed_media();
        let plain = bytes(2 * CHUNK_BYTES + 500);
        let meta = UploadMeta {
            user_id: "u".into(),
            filename: "rot.bin".into(),
            size: plain.len() as u64,
            created_at: crate::store::now_ms(),
            voice: None,
        };
        let id = media.uploads.create(meta).await.unwrap();
        media.uploads.append(id, 0, part(&plain)).await.unwrap();
        let data = media.uploads.session_dir(id).join(DATA_FILE);
        let mut raw = std::fs::read(&data).unwrap();
        raw[HEADER_BYTES + 10] ^= 1;
        std::fs::write(&data, raw).unwrap();

        assert!(
            media
                .uploads
                .begin_completion(id)
                .await
                .unwrap()
                .finish()
                .await
                .is_err()
        );
    }
}
