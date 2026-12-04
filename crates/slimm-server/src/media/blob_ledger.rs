// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tells the store where each sealed content blob lives.
//!
//! A sealed attachment's name is an HMAC only the data key can compute, and the backup never
//! holds the key, so the server records each sealed placement (name, ciphertext size and sha256)
//! in `sealed_blobs`. A placement is recorded after the sealed file is in place and before any
//! plain copy goes, so a backup taken at any moment finds every blob.

use std::fmt;
use std::io;
use std::sync::Arc;

use futures_util::future::BoxFuture;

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
    /// Content `sha256` with `suffix` is now stored sealed as `placement`.
    Placed {
        sha256: Vec<u8>,
        suffix: String,
        placement: Placement,
    },
    /// Content `sha256` with `suffix` is no longer stored sealed.
    Removed { sha256: Vec<u8>, suffix: String },
    /// The sealed file `stored_name` is gone, whatever content it held.
    RemovedStored { stored_name: String },
}

type Record = dyn Fn(LedgerChange) -> BoxFuture<'static, anyhow::Result<()>> + Send + Sync;

/// The store's record of sealed blobs, or nothing for a handle with no store behind it.
#[derive(Clone, Default)]
pub struct BlobLedger(Option<Arc<Record>>);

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
    pub fn new(
        record: impl Fn(LedgerChange) -> BoxFuture<'static, anyhow::Result<()>> + Send + Sync + 'static,
    ) -> Self {
        Self(Some(Arc::new(record)))
    }

    pub async fn record(&self, change: LedgerChange) -> io::Result<()> {
        match &self.0 {
            Some(record) => record(change).await.map_err(io::Error::other),
            None => Ok(()),
        }
    }
}
