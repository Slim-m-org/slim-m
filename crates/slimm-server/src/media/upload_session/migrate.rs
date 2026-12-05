// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Moves a plain session, opened before sealing was on, into the sealed format.
//!
//! The sealed copy is built in a scratch directory and moved in with `data.sealed` last, since
//! that file's presence is what makes a session sealed. A crash before it leaves the plain data
//! authoritative; a crash after it leaves a sealed session and a plain leftover the next call
//! removes.

use std::fs;
use std::io::{self, Read};
use std::path::Path;
use std::sync::Arc;

use super::{DATA_FILE, sealed};
use crate::media::blob_store::remove_file;
use crate::media::sealed_blob::BlobKeys;

const SCRATCH_DIR: &str = "migrating";

/// Seals the plain data of session `dir` and removes it; a sealed session only loses a leftover
/// plain copy. A failed seal removes its scratch, so its partial sealed copy holds no disk space.
pub(super) fn seal_plain_session(dir: &Path, keys: Arc<BlobKeys>) -> io::Result<()> {
    let plain = dir.join(DATA_FILE);
    let scratch = dir.join(SCRATCH_DIR);
    if sealed::is_sealed(dir) {
        remove_file(&plain)?;
        return super::disk::remove_dir(&scratch);
    }
    let sealed = build_sealed(dir, &plain, &scratch, keys);
    if sealed.is_err() {
        let _ = super::disk::remove_dir(&scratch);
    }
    sealed
}

fn build_sealed(dir: &Path, plain: &Path, scratch: &Path, keys: Arc<BlobKeys>) -> io::Result<()> {
    super::disk::remove_dir(scratch)?;
    fs::create_dir(scratch)?;
    sealed::create(scratch)?;
    let mut appender = sealed::Appender::open(scratch, keys)?;
    let mut source = fs::File::open(plain)?;
    let mut buf = vec![0u8; 1024 * 1024];
    loop {
        let n = source.read(&mut buf)?;
        if n == 0 {
            break;
        }
        appender.push(&buf[..n])?;
    }
    appender.save()?;
    fs::rename(
        scratch.join(sealed::PENDING_FILE),
        dir.join(sealed::PENDING_FILE),
    )?;
    fs::rename(scratch.join(sealed::DATA_FILE), dir.join(sealed::DATA_FILE))?;
    fs::File::open(dir)?.sync_all()?;
    remove_file(plain)?;
    super::disk::remove_dir(scratch)
}
