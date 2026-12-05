// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a session directory holds on disk, read and hashed outside [`super::Uploads`].

use std::io::{self, Read};
use std::path::{Path, PathBuf};

use sha2::{Digest, Sha256};

use super::{DATA_FILE, FinishedUpload, META_FILE, SNIFF_PREFIX_BYTES, UploadMeta, sealed};
use crate::media::to_hex;

/// The hash of a session's first `offset` bytes, carried between parts.
#[derive(Debug, Clone)]
pub(super) struct RunningHash {
    pub(super) offset: u64,
    hasher: Sha256,
    prefix: Vec<u8>,
}

impl RunningHash {
    pub(super) fn empty() -> Self {
        Self {
            offset: 0,
            hasher: Sha256::new(),
            prefix: Vec::with_capacity(SNIFF_PREFIX_BYTES),
        }
    }

    pub(super) fn update(&mut self, bytes: &[u8]) {
        if self.prefix.len() < SNIFF_PREFIX_BYTES {
            let take = (SNIFF_PREFIX_BYTES - self.prefix.len()).min(bytes.len());
            self.prefix.extend_from_slice(&bytes[..take]);
        }
        self.hasher.update(bytes);
        self.offset += bytes.len() as u64;
    }

    pub(super) fn finish(self) -> FinishedUpload {
        FinishedUpload {
            hex_id: to_hex(&self.hasher.finalize()),
            size: self.offset,
            sniff_prefix: self.prefix,
        }
    }
}

pub(super) fn read_meta(dir: &Path) -> Option<UploadMeta> {
    let bytes = std::fs::read(dir.join(META_FILE)).ok()?;
    serde_json::from_slice(&bytes).ok()
}

pub(super) fn activity_file(dir: &Path) -> PathBuf {
    if sealed::is_sealed(dir) {
        sealed::activity_file(dir)
    } else {
        dir.join(DATA_FILE)
    }
}

/// When the session last received a byte; the creation time until one arrives.
pub(super) fn last_activity_ms(dir: &Path, meta: &UploadMeta) -> i64 {
    std::fs::metadata(activity_file(dir))
        .and_then(|m| m.modified())
        .ok()
        .and_then(|at| at.duration_since(std::time::UNIX_EPOCH).ok())
        .map_or(meta.created_at, |since| since.as_millis() as i64)
}

/// Whether a session never received a byte and has been idle since before `idle_cutoff`: what a
/// client that gave up on a create leaves behind. Says nothing about a request writing it now.
pub(super) fn abandoned_empty(dir: &Path, meta: &UploadMeta, idle_cutoff: i64) -> bool {
    last_activity_ms(dir, meta) < idle_cutoff
        && read_status(dir).is_ok_and(|status| status.is_none_or(|(_, held)| held == 0))
}

pub(super) fn read_status(dir: &Path) -> io::Result<Option<(UploadMeta, u64)>> {
    let Some(meta) = read_meta(dir) else {
        return Ok(None);
    };
    if sealed::is_sealed(dir) {
        return sealed::held(dir).map(|held| Some((meta, held)));
    }
    match std::fs::metadata(dir.join(DATA_FILE)) {
        Ok(m) => Ok(Some((meta, m.len()))),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(e),
    }
}

pub(super) fn list_sessions(dir: &Path) -> io::Result<impl Iterator<Item = (PathBuf, UploadMeta)>> {
    Ok(std::fs::read_dir(dir)?
        .filter_map(Result::ok)
        .filter_map(|entry| {
            let path = entry.path();
            read_meta(&path).map(|meta| (path, meta))
        }))
}

pub(super) fn hash_file(mut file: impl Read) -> io::Result<FinishedUpload> {
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 1024 * 1024];
    let mut size: u64 = 0;
    let mut prefix = Vec::with_capacity(SNIFF_PREFIX_BYTES);
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 {
            break;
        }
        if prefix.len() < SNIFF_PREFIX_BYTES {
            let take = (SNIFF_PREFIX_BYTES - prefix.len()).min(n);
            prefix.extend_from_slice(&buf[..take]);
        }
        hasher.update(&buf[..n]);
        size += n as u64;
    }
    Ok(FinishedUpload {
        hex_id: to_hex(&hasher.finalize()),
        size,
        sniff_prefix: prefix,
    })
}

/// Removes a session directory, or a stray file where one should be; already gone is success.
pub(super) fn remove_dir(dir: &Path) -> io::Result<()> {
    let stray_file = std::fs::symlink_metadata(dir).is_ok_and(|m| !m.is_dir());
    let removed = if stray_file {
        std::fs::remove_file(dir)
    } else {
        std::fs::remove_dir_all(dir)
    };
    match removed {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e),
    }
}

pub(super) async fn blocking<T: Send + 'static>(
    f: impl FnOnce() -> io::Result<T> + Send + 'static,
) -> io::Result<T> {
    tokio::task::spawn_blocking(f)
        .await
        .unwrap_or_else(|e| Err(io::Error::other(e)))
}
