// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
use super::*;

fn keys() -> BlobKeys {
    BlobKeys::derive(&DataKey::from_bytes([7u8; 32]))
}

fn bytes(len: usize) -> Vec<u8> {
    (0..len).map(|i| (i * 31 % 251) as u8).collect()
}

#[test]
fn every_size_round_trips_and_matches_its_computed_length() {
    for len in [
        0,
        1,
        CHUNK_BYTES - 1,
        CHUNK_BYTES,
        CHUNK_BYTES + 1,
        3 * CHUNK_BYTES,
        200_000,
    ] {
        let plain = bytes(len);
        let sealed = seal(&keys(), &plain);
        assert_eq!(sealed.len() as u64, sealed_len(len as u64), "len {len}");
        assert_eq!(
            plain_len(sealed.len() as u64),
            Some(len as u64),
            "len {len}"
        );
        assert_eq!(open(&keys(), &sealed).unwrap(), plain, "len {len}");
    }
}

#[test]
fn a_size_no_plaintext_seals_to_has_no_plain_length() {
    assert_eq!(plain_len(HEADER_BYTES as u64 + 15), None);
    assert_eq!(plain_len(sealed_len(CHUNK_BYTES as u64) + 1), None);
    assert_eq!(plain_len(0), None);
}

#[test]
fn pushing_in_odd_pieces_gives_a_blob_that_opens_to_the_same_bytes() {
    let plain = bytes(3 * CHUNK_BYTES + 17);
    let mut sealer = Sealer::new(&keys());
    let mut sealed = sealer.header().to_vec();
    for piece in plain.chunks(9_999) {
        sealed.extend(sealer.push(piece));
    }
    sealed.extend(sealer.finish());
    assert_eq!(open(&keys(), &sealed).unwrap(), plain);
}

#[test]
fn identical_content_gets_a_fresh_salt_and_ciphertext() {
    let plain = bytes(1000);
    assert_ne!(seal(&keys(), &plain), seal(&keys(), &plain));
}

/// Computed independently with Python's `cryptography` (HKDF-SHA256, ChaCha20-Poly1305).
#[test]
fn known_answer_vector() {
    let mut sealer = Sealer::with_salt(&keys(), [9u8; 32]);
    let mut sealed = sealer.header().to_vec();
    sealed.extend(sealer.push(b"slim-m"));
    sealed.extend(sealer.finish());
    assert_eq!(
        super::super::to_hex(&sealed),
        "534c4d424c4f420109090909090909090909090909090909090909090909090909090909090909098c20db2f58a386169798b4042490544aefc1f1591160"
    );
}

#[test]
fn a_truncated_blob_never_opens_short() {
    let sealed = seal(&keys(), &bytes(2 * CHUNK_BYTES + 5));
    let cut = &sealed[..chunk_offset(2) as usize];
    assert_eq!(open(&keys(), cut), Err(BlobError::Corrupt));
}

#[test]
fn a_flipped_byte_or_the_wrong_key_fails() {
    let mut sealed = seal(&keys(), &bytes(500));
    let other = BlobKeys::derive(&DataKey::from_bytes([8u8; 32]));
    assert_eq!(open(&other, &sealed), Err(BlobError::Corrupt));
    sealed[HEADER_BYTES + 3] ^= 1;
    assert_eq!(open(&keys(), &sealed), Err(BlobError::Corrupt));
}

#[test]
fn swapped_chunks_fail() {
    let mut sealed = seal(&keys(), &bytes(3 * CHUNK_BYTES));
    let (a, b) = (chunk_offset(0) as usize, chunk_offset(1) as usize);
    let first = sealed[a..b].to_vec();
    let second = sealed[b..b + SEALED_CHUNK_BYTES].to_vec();
    sealed[a..b].copy_from_slice(&second);
    sealed[b..b + SEALED_CHUNK_BYTES].copy_from_slice(&first);
    assert_eq!(open(&keys(), &sealed), Err(BlobError::Corrupt));
}

#[test]
fn a_plain_file_is_not_a_blob() {
    assert_eq!(open(&keys(), &bytes(5000)), Err(BlobError::NotABlob));
}

#[test]
fn one_chunk_opens_alone_for_a_range_read() {
    let plain = bytes(3 * CHUNK_BYTES + 100);
    let sealed = seal(&keys(), &plain);
    let opener = Opener::new(&keys(), &sealed[..HEADER_BYTES], sealed.len() as u64).unwrap();
    let index = chunk_of(2 * CHUNK_BYTES as u64 + 10);
    let start = chunk_offset(index) as usize;
    let chunk = opener
        .open_chunk(index, &sealed[start..start + SEALED_CHUNK_BYTES])
        .unwrap();
    assert_eq!(chunk, plain[2 * CHUNK_BYTES..3 * CHUNK_BYTES]);
}

/// Computed independently with Python's `cryptography` (HKDF-SHA256, HMAC-SHA256).
#[test]
fn stored_name_known_answer() {
    assert_eq!(
        keys().stored_name(&[3u8; 32]),
        "d4eed94b8623c27099b57793f3afc57eb2cb009521d3f66a7da273f8161e2759"
    );
}

#[test]
fn stored_names_are_keyed_and_stable() {
    let sha = [3u8; 32];
    assert_eq!(keys().stored_name(&sha), keys().stored_name(&sha));
    let other = BlobKeys::derive(&DataKey::from_bytes([8u8; 32]));
    assert_ne!(keys().stored_name(&sha), other.stored_name(&sha));
    assert_ne!(keys().stored_name(&sha), super::super::to_hex(&sha));
    assert_eq!(keys().stored_name(&sha).len(), 64);
}

#[test]
fn a_rewritten_tail_never_reuses_a_nonce_and_opens_only_where_it_belongs() {
    let salt = [4u8; 32];
    let first = keys().seal_pending(&salt, 3, b"tail");
    let second = keys().seal_pending(&salt, 3, b"tail");
    assert_ne!(
        first[8..32],
        second[8..32],
        "every write draws a fresh nonce"
    );
    assert_eq!(pending_index(&first), Some(3));
    assert_eq!(
        keys().open_pending(&salt, &first).unwrap(),
        (3, b"tail".to_vec())
    );

    let mut moved = first.clone();
    moved[..8].copy_from_slice(&4u64.to_be_bytes());
    assert_eq!(keys().open_pending(&salt, &moved), Err(BlobError::Corrupt));
    assert_eq!(
        keys().open_pending(&[5u8; 32], &first),
        Err(BlobError::Corrupt)
    );
    assert_eq!(pending_index(&first[..PENDING_OVERHEAD - 1]), None);
}

#[test]
fn chunks_sealed_one_by_one_open_as_a_streamed_blob() {
    let plain = bytes(2 * CHUNK_BYTES + 9);
    let header = new_header();
    let salt = salt_of(&header).unwrap();
    let cipher = ChunkCipher::new(&keys(), &salt);
    let mut sealed = header.to_vec();
    let pieces: Vec<&[u8]> = plain.chunks(CHUNK_BYTES).collect();
    for (index, piece) in pieces.iter().enumerate() {
        let last = index + 1 == pieces.len();
        sealed.extend(cipher.seal(index as u64, last, piece));
    }
    assert_eq!(open(&keys(), &sealed).unwrap(), plain);
    assert_eq!(
        cipher.open(
            0,
            true,
            &sealed[chunk_offset(0) as usize..chunk_offset(1) as usize]
        ),
        Err(BlobError::Corrupt),
        "the last-chunk flag is part of the nonce"
    );
}
