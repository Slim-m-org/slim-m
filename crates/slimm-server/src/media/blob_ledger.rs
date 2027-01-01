// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tells the store where each sealed content blob lives, and what each profile picture holds.
//!
//! A sealed attachment's name is an HMAC only the data key can compute, and the backup never
//! holds the key, so the server records each sealed placement (name, ciphertext size and sha256)
//! in `sealed_blobs`. A first placement is recorded once its file is in place, and one that
//! replaces a recorded file just before it does, so a crash never leaves a row that disagrees
//! with a file that still opens. Either way it is recorded before any plain copy goes, so a backup
//! taken at any moment finds every blob.
//!
//! A profile picture keeps a fixed name and is replaced in place, so `profile_files` records the
//! file each one is stored as, once it is in place, for the backup to tell a changed picture from
//! a damaged one.

use std::fmt;
use std::io;
use std::sync::Arc;

use futures_util::future::BoxFuture;

use super::second_files::SecondFiles;

/// Where a sealed content blob was placed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Placement {
    pub stored_name: String,
    pub stored_size: u64,
    pub stored_sha256: [u8; 32],
}

/// One change to the record of sealed blobs.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LedgerChange {
    /// Content `sha256` with `suffix` is now stored sealed as `placement`. A row naming another
    /// file is never re-pointed: the file it names may be the only copy some key opens.
    Placed {
        sha256: Vec<u8>,
        suffix: String,
        placement: Placement,
    },
    /// Content `sha256` with `suffix` is no longer stored sealed.
    Removed { sha256: Vec<u8>, suffix: String },
    /// The sealed file `stored_name` is gone, whatever content it held.
    RemovedStored { stored_name: String },
    /// Profile picture `name` is now stored as `placement`, plain or sealed.
    ProfilePlaced { name: String, placement: Placement },
    /// Profile picture `name` is gone in both formats.
    ProfileRemoved { name: String },
}

type Record = dyn Fn(LedgerChange) -> BoxFuture<'static, anyhow::Result<()>> + Send + Sync;
type Lookup =
    dyn Fn(Vec<u8>, String) -> BoxFuture<'static, anyhow::Result<Option<Placement>>> + Send + Sync;

struct Ledger {
    record: Box<Record>,
    lookup: Box<Lookup>,
}

type StoredSmall = dyn Fn(Vec<u8>) -> BoxFuture<'static, anyhow::Result<bool>> + Send + Sync;

/// Hears of files that came and went.
type Second = Option<SecondFiles>;

/// The store's record of sealed blobs, or nothing for a handle with no store behind it.
#[derive(Clone, Default)]
pub struct BlobLedger(Option<Arc<Ledger>>, Second, Option<Arc<StoredSmall>>);

impl fmt::Debug for BlobLedger {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(if self.0.is_some() {
            "BlobLedger"
        } else {
            "BlobLedger(none)"
        })
    }
}

impl BlobLedger {
    /// A ledger that applies each change with `record` and reads a row back with `lookup`.
    pub fn new(
        record: impl Fn(LedgerChange) -> BoxFuture<'static, anyhow::Result<()>> + Send + Sync + 'static,
        lookup: impl Fn(Vec<u8>, String) -> BoxFuture<'static, anyhow::Result<Option<Placement>>>
        + Send
        + Sync
        + 'static,
    ) -> Self {
        let ledger = Ledger {
            record: Box::new(record),
            lookup: Box::new(lookup),
        };
        Self(Some(Arc::new(ledger)), None, None)
    }

    /// The same ledger, which also answers whether an attachment's smaller file took its place.
    pub fn with_stored_small(
        mut self,
        stored_small: impl Fn(Vec<u8>) -> BoxFuture<'static, anyhow::Result<bool>>
        + Send
        + Sync
        + 'static,
    ) -> Self {
        self.2 = Some(Arc::new(stored_small));
        self
    }

    /// Whether the smaller file of attachment `sha256_hex` is the one to read.
    pub(super) async fn is_stored_small(&self, sha256_hex: &str) -> io::Result<bool> {
        match (&self.2, super::from_hex(sha256_hex)) {
            (Some(stored_small), Some(sha256)) => {
                stored_small(sha256).await.map_err(io::Error::other)
            }
            _ => Ok(false),
        }
    }

    /// The same ledger, whose files have a second place.
    pub fn with_second_files(mut self, files: Option<SecondFiles>) -> Self {
        self.1 = files;
        self
    }

    pub fn second_files(&self) -> Option<&SecondFiles> {
        self.1.as_ref()
    }

    /// The sealed file `name` lies in its place and is recorded, now or already before.
    pub(super) fn placed(&self, name: &str) {
        if let Some(second) = &self.1 {
            second.placed(name);
        }
    }

    pub async fn record(&self, change: LedgerChange) -> io::Result<()> {
        let Some(ledger) = &self.0 else {
            return Ok(());
        };
        let is_gone = !matches!(
            change,
            LedgerChange::Placed { .. } | LedgerChange::ProfilePlaced { .. }
        );
        (ledger.record)(change).await.map_err(io::Error::other)?;
        if let Some(second) = self.1.as_ref().filter(|_| is_gone) {
            second.freed();
        }
        Ok(())
    }

    /// Where content `sha256` with `suffix` is recorded as stored sealed, if it is.
    pub async fn recorded(&self, sha256: Vec<u8>, suffix: String) -> io::Result<Option<Placement>> {
        match &self.0 {
            Some(ledger) => (ledger.lookup)(sha256, suffix)
                .await
                .map_err(io::Error::other),
            None => Ok(None),
        }
    }
}
