// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The key that seals secrets the server must read back, kept out of the database.
//!
//! A TOTP secret cannot be hashed, so it is encrypted instead; with the key beside it in the
//! database that would buy nothing. The key comes from `SLIMM_DATA_KEY`, `SLIMM_DATA_KEY_FILE` or
//! a file next to the database (see [`source`]). A copy of the database alone, a Litestream
//! replica included, therefore cannot read the secrets sealed with it. The identity seed is one of
//! them once the key is recoverable, see `identity::seed`.

pub mod handed_over;
pub mod source;

use std::path::{Path, PathBuf};

use anyhow::{Context, bail};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use crypto_secretbox::aead::{Aead, KeyInit};
use crypto_secretbox::{Key, Nonce, XSalsa20Poly1305};
use rand_core::{OsRng, RngCore};
use sha2::{Digest, Sha256};
use zeroize::{Zeroize, Zeroizing};

pub(crate) const KEY_BYTES: usize = 32;
const NONCE_BYTES: usize = 24;
const SEALED_PREFIX: &str = "enc1:";
const CHECKSUM_CONTEXT: &[u8] = b"slim-m data key checksum v1\n";
/// The file name next to the database; backups must carry it, see docs/OPERATING.md.
pub const KEY_FILE_NAME: &str = "slimm-data.key";

/// A 32-byte symmetric key, wiped from memory when dropped. Not `Debug`, so it cannot reach a log.
#[derive(Clone)]
pub struct DataKey {
    cipher: XSalsa20Poly1305,
    raw: [u8; KEY_BYTES],
}

impl Drop for DataKey {
    fn drop(&mut self) {
        self.raw.zeroize();
    }
}

impl DataKey {
    pub fn from_bytes(bytes: [u8; KEY_BYTES]) -> Self {
        Self {
            cipher: XSalsa20Poly1305::new(&Key::from(bytes)),
            raw: bytes,
        }
    }

    /// The key as it is stored and exported: base64 of the 32 bytes.
    pub fn to_base64(&self) -> String {
        BASE64.encode(self.raw)
    }

    /// Four hex digits, a dash and four more, that an operator types back to confirm the exported
    /// copy is the right key. It reveals nothing of the key a 32-bit hash could not.
    pub fn checksum(&self) -> String {
        let digest = Sha256::new_with_prefix(CHECKSUM_CONTEXT)
            .chain_update(self.raw)
            .finalize();
        let hex = crate::media::to_hex(&digest[..4]);
        format!("{}-{}", &hex[..4], &hex[4..])
    }

    /// Whether `typed` is this key's [`Self::checksum`], ignoring case, spaces and the dash.
    pub fn checksum_matches(&self, typed: &str) -> bool {
        let squash = |text: &str| {
            text.chars()
                .filter(char::is_ascii_alphanumeric)
                .collect::<String>()
                .to_ascii_lowercase()
        };
        squash(typed) == squash(&self.checksum())
    }

    /// A 32-byte subkey for one purpose, `info` naming it; subkeys for different purposes are unrelated.
    pub(crate) fn subkey(&self, info: &[u8]) -> [u8; KEY_BYTES] {
        let mut out = [0u8; KEY_BYTES];
        hkdf::Hkdf::<Sha256>::new(None, &self.raw)
            .expand(info, &mut out)
            .expect("32 bytes is a valid HKDF-SHA256 output length");
        out
    }

    /// A key that lives only in this process: for tests and for tools that never touch a secret.
    pub fn ephemeral() -> Self {
        Self::from_bytes(random_bytes())
    }

    /// Seals `plaintext` for the row `context` names; opening it for any other row fails.
    pub fn seal(&self, context: &str, plaintext: &str) -> anyhow::Result<String> {
        self.seal_prefixed(SEALED_PREFIX, context, plaintext)
    }

    /// As [`Self::seal`] under a caller-chosen version prefix, so a kind of value can be told apart.
    pub fn seal_prefixed(
        &self,
        prefix: &str,
        context: &str,
        plaintext: &str,
    ) -> anyhow::Result<String> {
        let nonce_bytes: [u8; NONCE_BYTES] = random_bytes();
        let bound = format!("{context}\n{plaintext}");
        let ciphertext = self
            .cipher
            .encrypt(&Nonce::from(nonce_bytes), bound.as_bytes())
            .map_err(|_| anyhow::anyhow!("sealing failed"))?;
        let mut blob = nonce_bytes.to_vec();
        blob.extend_from_slice(&ciphertext);
        Ok(format!("{prefix}{}", BASE64.encode(blob)))
    }

    /// The plaintext of a [`Self::seal`] output for the same `context`. A value that was never
    /// sealed is returned as is: it predates sealing and the startup pass has yet to reach it.
    pub fn open(&self, context: &str, stored: &str) -> anyhow::Result<String> {
        let Some(encoded) = stored.strip_prefix(SEALED_PREFIX) else {
            return Ok(stored.to_owned());
        };
        self.open_encoded(context, encoded)
    }

    /// Opens a [`Self::seal_prefixed`] output; a value without `prefix` is an error.
    pub fn open_prefixed(
        &self,
        prefix: &str,
        context: &str,
        stored: &str,
    ) -> anyhow::Result<String> {
        let encoded = stored.strip_prefix(prefix).context("value is not sealed")?;
        self.open_encoded(context, encoded)
    }

    fn open_encoded(&self, context: &str, encoded: &str) -> anyhow::Result<String> {
        let blob = BASE64
            .decode(encoded)
            .context("sealed value is not base64")?;
        if blob.len() <= NONCE_BYTES {
            bail!("sealed value is truncated");
        }
        let (nonce, ciphertext) = blob.split_at(NONCE_BYTES);
        let nonce: [u8; NONCE_BYTES] = nonce.try_into().expect("split at the nonce length");
        let bound = self
            .cipher
            .decrypt(&Nonce::from(nonce), ciphertext)
            .map_err(|_| anyhow::anyhow!("the data key does not open this value"))?;
        let bound = String::from_utf8(bound).context("sealed value is not text")?;
        match bound.split_once('\n') {
            Some((bound_to, plaintext)) if bound_to == context => Ok(plaintext.to_owned()),
            _ => bail!("sealed value belongs to another row"),
        }
    }

    pub fn is_sealed(stored: &str) -> bool {
        stored.starts_with(SEALED_PREFIX)
    }
}

pub(crate) fn random_bytes<const N: usize>() -> [u8; N] {
    let mut bytes = [0u8; N];
    OsRng
        .try_fill_bytes(&mut bytes)
        .expect("the operating system has entropy");
    bytes
}

pub(crate) fn key_file_path(database_path: &str) -> PathBuf {
    Path::new(database_path)
        .parent()
        .filter(|dir| !dir.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."))
        .join(KEY_FILE_NAME)
}

pub(crate) fn parse_key(text: &str) -> anyhow::Result<DataKey> {
    let bytes = Zeroizing::new(BASE64.decode(text).context("not base64")?);
    let bytes: [u8; KEY_BYTES] = bytes
        .as_slice()
        .try_into()
        .map_err(|_| anyhow::anyhow!("must be exactly {KEY_BYTES} bytes"))?;
    Ok(DataKey::from_bytes(bytes))
}

/// The text of the key file at `path`, or `None` when it holds no key: it is missing, empty as a
/// failed write by an earlier version left it, or only whitespace. The one test of "holds a key".
pub(crate) fn key_file_text(path: &Path) -> std::io::Result<Option<String>> {
    match std::fs::read_to_string(path) {
        Ok(text) if text.trim().is_empty() => Ok(None),
        Ok(text) => Ok(Some(text)),
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(err) => Err(err),
    }
}

/// Whether the file at `path` holds a key. An unreadable one counts, so its error surfaces where
/// it is read instead of a new key quietly replacing it.
pub(crate) fn key_file_present(path: &Path) -> bool {
    !matches!(key_file_text(path), Ok(None))
}

/// Creates the key file exclusively, so two processes starting together agree on one key.
///
/// The key is written and synced to a temp file first and then linked into place, so the key
/// file is never visible half written and a failed write leaves nothing behind.
pub(crate) fn create_key_file(path: &Path) -> anyhow::Result<DataKey> {
    let bytes: [u8; KEY_BYTES] = random_bytes();
    let temp = path.with_file_name(format!(".{KEY_FILE_NAME}.tmp-{}", uuid::Uuid::now_v7()));
    let placed = write_private_synced(&temp, &BASE64.encode(bytes))
        .and_then(|()| std::fs::hard_link(&temp, path));
    let _ = std::fs::remove_file(&temp);
    if placed.is_ok() {
        crate::media::sync_folder_of(path);
    }
    match placed {
        Ok(()) => {
            tracing::info!(path = %path.display(), "created the data key file; back it up with the database");
            Ok(DataKey::from_bytes(bytes))
        }
        Err(err) if err.kind() == std::io::ErrorKind::AlreadyExists => {
            let text = std::fs::read_to_string(path).with_context(|| path.display().to_string())?;
            parse_key(text.trim()).with_context(|| path.display().to_string())
        }
        Err(err) => Err(err).with_context(|| path.display().to_string()),
    }
}

fn write_private_synced(path: &Path, text: &str) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::OpenOptionsExt;

    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(path)?;
    writeln!(file, "{text}")?;
    file.sync_all()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_sealed_value_opens_only_for_its_own_row() {
        let key = DataKey::ephemeral();
        let sealed = key.seal("user-a", "JBSWY3DPEHPK3PXP").unwrap();
        assert!(DataKey::is_sealed(&sealed));
        assert!(!sealed.contains("JBSWY3DPEHPK3PXP"));
        assert_eq!(key.open("user-a", &sealed).unwrap(), "JBSWY3DPEHPK3PXP");
        assert!(key.open("user-b", &sealed).is_err());
    }

    /// Sealed by `crypto_secretbox` 0.2.0-pre.0, which wrote every secret stored before 2026-11.
    #[test]
    fn a_value_sealed_by_the_earlier_crate_still_opens() {
        let key = DataKey::from_bytes(std::array::from_fn(|i| i as u8));
        let sealed = "enc1:oKGio6SlpqeoqaqrrK2ur7CxsrO0tba3xTsvhOoSj7FuOHpVDFalOEPm0mivB+3kNXhsEsXsJoMcy5udadNY";
        assert_eq!(key.open("user-a", sealed).unwrap(), "JBSWY3DPEHPK3PXP");
    }

    #[test]
    fn another_key_cannot_open_it() {
        let sealed = DataKey::ephemeral().seal("u", "secret").unwrap();
        assert!(DataKey::ephemeral().open("u", &sealed).is_err());
    }

    #[test]
    fn an_unsealed_legacy_value_passes_through() {
        assert_eq!(
            DataKey::ephemeral().open("u", "JBSWY3DPEHPK3PXP").unwrap(),
            "JBSWY3DPEHPK3PXP"
        );
    }

    #[test]
    fn a_tampered_value_is_refused() {
        let key = DataKey::ephemeral();
        let sealed = key.seal("u", "secret").unwrap();
        let mut blob = BASE64
            .decode(sealed.strip_prefix(SEALED_PREFIX).unwrap())
            .unwrap();
        *blob.last_mut().unwrap() ^= 1;
        let tampered = format!("{SEALED_PREFIX}{}", BASE64.encode(blob));
        assert!(key.open("u", &tampered).is_err());
    }

    #[test]
    fn a_failed_key_write_leaves_no_key_file_and_no_temp_file() {
        let dir = std::env::temp_dir().join(format!("slimm-data-key-{}", uuid::Uuid::now_v7()));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join(KEY_FILE_NAME);
        let missing_dir = dir.join("gone").join(KEY_FILE_NAME);

        assert!(create_key_file(&missing_dir).is_err());
        assert!(!path.exists());
        assert_eq!(std::fs::read_dir(&dir).unwrap().count(), 0);
        std::fs::remove_dir_all(&dir).unwrap();
    }
}
