// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which picture is being made smaller, so that one that ends the server is left out afterwards.

use std::io;
use std::sync::LazyLock;

use rand_core::{OsRng, RngCore};

use super::picture::Looked;
use crate::store::Store;

/// The server may stop by chance while it is at a picture, but hardly twice at the same one.
const TRIES: i64 = 2;

/// Which run of the server this is.
static LIFE: LazyLock<i64> = LazyLock::new(|| (OsRng.next_u64() >> 1) as i64);

/// Does `work` for the picture `sha256`, unless the server stopped in the middle of it before.
pub(crate) async fn noted<T>(
    store: &Store,
    sha256: &[u8],
    work: impl Future<Output = io::Result<Looked<T>>>,
) -> anyhow::Result<Looked<T>> {
    if store.begin_smaller_try(sha256, *LIFE).await? > TRIES {
        let id = crate::media::to_hex(sha256);
        tracing::warn!(attachment = %id, "the server stopped twice at this picture; it stays as it is");
        return Ok(Looked::TooLarge);
    }
    let looked = work.await;
    store.end_smaller_try(sha256).await?;
    Ok(looked?)
}
