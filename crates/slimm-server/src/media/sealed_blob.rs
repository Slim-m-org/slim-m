// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The `slim-m blob v1` format: a blob sealed at rest under the data key (sealed-transport plan 3.8).
//!
//! A 40-byte header (magic with the version, then 32 random salt bytes) is followed by independent
//! 64 KiB plaintext chunks, each ChaCha20-Poly1305 under a per-blob key derived from the salt, with
//! the nonce built from the chunk index and a last-chunk flag. A stored offset maps straight to a
//! plaintext offset, so a range read opens only the chunks it touches, and a truncated or reordered
//! file fails to open instead of yielding a shorter plaintext.

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce};
use hmac::{Hmac, Mac};
use sha2::Sha256;

use crate::data_key::{DataKey, random_bytes};

/// Plaintext bytes in every chunk but the last.
pub const CHUNK_BYTES: usize = 64 * 1024;
const TAG_BYTES: usize = 16;
const SALT_BYTES: usize = 32;
pub(super) const MAGIC: &[u8; 8] = b"SLMBLOB\x01";
/// The header in front of the first chunk.
pub const HEADER_BYTES: usize = MAGIC.len() + SALT_BYTES;
/// One full chunk as stored.
pub const SEALED_CHUNK_BYTES: usize = CHUNK_BYTES + TAG_BYTES;

const CONTENT_INFO: &[u8] = b"slim-m blob v1";
const NAME_INFO: &[u8] = b"slim-m blob v1 name";
/// Prefixes a fixed name, so it can never collide with a 32-byte content hash.
const NAMED_LABEL: &[u8] = b"slim-m named\0";

/// Why a sealed blob could not be opened. Never says which byte, so it leaks nothing.
#[derive(Debug, PartialEq, Eq)]
pub enum BlobError {
    NotABlob,
    Corrupt,
}

impl std::fmt::Display for BlobError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::NotABlob => "not a slim-m blob v1 file",
            Self::Corrupt => "the sealed blob is truncated or does not match its key",
        })
    }
}

impl std::error::Error for BlobError {}

/// The data-key subkeys behind every sealed blob. Not `Debug`, so they cannot reach a log.
#[derive(Clone)]
pub struct BlobKeys {
    content: [u8; 32],
    name: [u8; 32],
}

impl BlobKeys {
    pub fn derive(key: &DataKey) -> Self {
        Self {
            content: key.subkey(CONTENT_INFO),
            name: key.subkey(NAME_INFO),
        }
    }

    /// The on-disk name for content whose SHA-256 is `sha256`: an HMAC, so a listing of the media
    /// directory does not reveal which known files are stored.
    pub fn stored_name(&self, sha256: &[u8; 32]) -> String {
        self.mac_hex(&[sha256])
    }

    /// The on-disk name for a blob with a fixed name, such as a user's avatar.
    pub fn named(&self, name: &str) -> String {
        self.mac_hex(&[NAMED_LABEL, name.as_bytes()])
    }

    fn mac_hex(&self, parts: &[&[u8]]) -> String {
        let mut mac =
            <Hmac<Sha256> as Mac>::new_from_slice(&self.name).expect("HMAC takes any key length");
        for part in parts {
            mac.update(part);
        }
        super::to_hex(&mac.finalize().into_bytes())
    }

    fn cipher(&self, salt: &[u8; SALT_BYTES]) -> ChaCha20Poly1305 {
        let mut key = [0u8; 32];
        hkdf::Hkdf::<Sha256>::new(Some(salt), &self.content)
            .expand(CONTENT_INFO, &mut key)
            .expect("32 bytes is a valid HKDF-SHA256 output length");
        ChaCha20Poly1305::new(Key::from_slice(&key))
    }
}

fn nonce(index: u64, last: bool) -> Nonce {
    let mut bytes = [0u8; 12];
    bytes[..8].copy_from_slice(&index.to_be_bytes());
    bytes[8] = u8::from(last);
    Nonce::from(bytes)
}

fn chunk_count(plain_len: u64) -> u64 {
    plain_len.div_ceil(CHUNK_BYTES as u64).max(1)
}

/// The stored size of a blob with `plain_len` plaintext bytes.
pub fn sealed_len(plain_len: u64) -> u64 {
    HEADER_BYTES as u64 + plain_len + chunk_count(plain_len) * TAG_BYTES as u64
}

/// The plaintext size of a stored blob of `sealed_len` bytes, or `None` when no plaintext seals to it.
pub fn plain_len(sealed_len: u64) -> Option<u64> {
    let body = sealed_len.checked_sub(HEADER_BYTES as u64 + TAG_BYTES as u64)?;
    let chunks = (body + TAG_BYTES as u64)
        .div_ceil(SEALED_CHUNK_BYTES as u64)
        .max(1);
    let plain = body + TAG_BYTES as u64 - chunks * TAG_BYTES as u64;
    (self::sealed_len(plain) == sealed_len).then_some(plain)
}

/// Where chunk `index` starts in the stored file.
pub fn chunk_offset(index: u64) -> u64 {
    HEADER_BYTES as u64 + index * SEALED_CHUNK_BYTES as u64
}

/// The chunk holding plaintext byte `offset`.
pub fn chunk_of(offset: u64) -> u64 {
    offset / CHUNK_BYTES as u64
}

/// Seals a stream of plaintext chunk by chunk; [`Sealer::header`] goes first in the file.
pub struct Sealer {
    cipher: ChaCha20Poly1305,
    header: [u8; HEADER_BYTES],
    index: u64,
    pending: Vec<u8>,
}

impl Sealer {
    pub fn new(keys: &BlobKeys) -> Self {
        Self::with_salt(keys, random_bytes())
    }

    fn with_salt(keys: &BlobKeys, salt: [u8; SALT_BYTES]) -> Self {
        let mut header = [0u8; HEADER_BYTES];
        header[..MAGIC.len()].copy_from_slice(MAGIC);
        header[MAGIC.len()..].copy_from_slice(&salt);
        Self {
            cipher: keys.cipher(&salt),
            header,
            index: 0,
            pending: Vec::with_capacity(CHUNK_BYTES),
        }
    }

    pub fn header(&self) -> &[u8; HEADER_BYTES] {
        &self.header
    }

    /// Takes more plaintext and returns the sealed bytes of every chunk it completed. A full chunk is
    /// held back until more arrives, since only [`Sealer::finish`] knows which chunk is last.
    pub fn push(&mut self, mut bytes: &[u8]) -> Vec<u8> {
        let mut out = Vec::new();
        while !bytes.is_empty() {
            if self.pending.len() == CHUNK_BYTES {
                out.extend(self.seal_pending(false));
            }
            let take = (CHUNK_BYTES - self.pending.len()).min(bytes.len());
            self.pending.extend_from_slice(&bytes[..take]);
            bytes = &bytes[take..];
        }
        out
    }

    /// Seals what is left as the last chunk; an empty blob is one empty last chunk.
    pub fn finish(mut self) -> Vec<u8> {
        self.seal_pending(true)
    }

    fn seal_pending(&mut self, last: bool) -> Vec<u8> {
        let sealed = self
            .cipher
            .encrypt(&nonce(self.index, last), self.pending.as_slice())
            .expect("ChaCha20-Poly1305 encrypts any chunk under 256 GiB");
        self.index += 1;
        self.pending.clear();
        sealed
    }
}

/// Opens chunks of one sealed blob, given its header.
pub struct Opener {
    cipher: ChaCha20Poly1305,
    chunks: u64,
}

impl Opener {
    /// `sealed_len` is the stored file's size, which fixes how many chunks it must have.
    pub fn new(keys: &BlobKeys, header: &[u8], sealed_len: u64) -> Result<Self, BlobError> {
        if header.len() < HEADER_BYTES || &header[..MAGIC.len()] != MAGIC {
            return Err(BlobError::NotABlob);
        }
        let plain = plain_len(sealed_len).ok_or(BlobError::Corrupt)?;
        let salt: [u8; SALT_BYTES] = header[MAGIC.len()..HEADER_BYTES]
            .try_into()
            .expect("the slice is SALT_BYTES long");
        Ok(Self {
            cipher: keys.cipher(&salt),
            chunks: chunk_count(plain),
        })
    }

    pub fn chunks(&self) -> u64 {
        self.chunks
    }

    /// Opens chunk `index` from its stored bytes.
    pub fn open_chunk(&self, index: u64, sealed: &[u8]) -> Result<Vec<u8>, BlobError> {
        if index >= self.chunks {
            return Err(BlobError::Corrupt);
        }
        let last = index + 1 == self.chunks;
        self.cipher
            .decrypt(&nonce(index, last), Payload::from(sealed))
            .map_err(|_| BlobError::Corrupt)
    }
}

/// Seals a whole blob held in memory.
pub fn seal(keys: &BlobKeys, plaintext: &[u8]) -> Vec<u8> {
    let mut sealer = Sealer::new(keys);
    let mut out = Vec::with_capacity(sealed_len(plaintext.len() as u64) as usize);
    out.extend_from_slice(sealer.header());
    out.extend(sealer.push(plaintext));
    out.extend(sealer.finish());
    out
}

/// Opens a whole blob held in memory.
pub fn open(keys: &BlobKeys, sealed: &[u8]) -> Result<Vec<u8>, BlobError> {
    let opener = Opener::new(keys, sealed, sealed.len() as u64)?;
    let mut out = Vec::new();
    for index in 0..opener.chunks() {
        let start = chunk_offset(index) as usize;
        let end = (start + SEALED_CHUNK_BYTES).min(sealed.len());
        out.extend(opener.open_chunk(index, &sealed[start..end])?);
    }
    Ok(out)
}

#[cfg(test)]
mod tests;
