// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Keeping the blob ledger true to the data key: a sealed blob's stored name is an HMAC of its
//! content under the key, so a row whose name the key does not produce was sealed by another one.
//! Such rows move to `lost_sealed_blobs` and back, never away, so a wrong key cannot cost a file.

use futures_util::TryStreamExt;
use sqlx::SqliteConnection;

use super::{Store, now_ms};
use crate::data_key::DataKey;
use crate::data_key::source::Probe;
use crate::media::sealed_blob::BlobKeys;

type LedgerRow = (Vec<u8>, String, String);

const LEDGER: &str = "SELECT sha256, suffix, stored_name FROM sealed_blobs";
const SET_ASIDE: &str = "SELECT sha256, suffix, stored_name FROM lost_sealed_blobs";

/// Whether `keys` name the content `sha256` with `suffix` as `stored`.
fn named_by(keys: &BlobKeys, (sha256, suffix, stored): &LedgerRow) -> bool {
    let Ok(sha) = <[u8; 32]>::try_from(sha256.as_slice()) else {
        return false;
    };
    format!("{}{suffix}", keys.stored_name(&sha)) == *stored
}

/// The stored names of the rows `select` reads that `wanted` picks, a row at a time, since the
/// ledger has a row per sealed blob and usually none is picked.
async fn picked_names(
    conn: &mut SqliteConnection,
    select: &'static str,
    wanted: impl Fn(&LedgerRow) -> bool,
) -> anyhow::Result<Vec<String>> {
    let mut rows = sqlx::query_as::<_, LedgerRow>(select).fetch(conn);
    let mut picked = Vec::new();
    while let Some(row) = rows.try_next().await? {
        if wanted(&row) {
            picked.push(row.2);
        }
    }
    Ok(picked)
}

/// What [`Store::reconcile_blob_ledger`] moved.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct LedgerReconcile {
    /// Rows the current key did not seal, now set aside.
    pub lost: usize,
    /// Rows set aside earlier that the current key did seal, now back in the ledger.
    pub restored: usize,
}

impl Store {
    /// Whether `key` sealed every recorded blob.
    pub(crate) async fn probe_sealed_blobs(&self, key: &DataKey) -> anyhow::Result<Probe> {
        let keys = BlobKeys::derive(key);
        let mut rows = sqlx::query_as::<_, LedgerRow>(LEDGER).fetch(&self.pool);
        let mut probe = Probe::NoRows;
        while let Some(row) = rows.try_next().await? {
            if !named_by(&keys, &row) {
                return Ok(Probe::Fails);
            }
            probe = Probe::Opens;
        }
        Ok(probe)
    }

    /// Sets aside every ledger row the current key did not seal and brings back every set-aside row
    /// it did, dropping set-aside rows whose attachment is gone. Run before anything writes a blob.
    pub async fn reconcile_blob_ledger(&self) -> anyhow::Result<LedgerReconcile> {
        let keys = self.blob_keys();
        let now = now_ms();
        let mut tx = self.begin_write().await?;
        let lost = picked_names(&mut tx, LEDGER, |row| !named_by(&keys, row)).await?;
        for stored in &lost {
            sqlx::query(
                "INSERT OR IGNORE INTO lost_sealed_blobs
                     (stored_name, sha256, suffix, stored_size, stored_sha256, lost_at)
                 SELECT stored_name, sha256, suffix, stored_size, stored_sha256, ?
                 FROM sealed_blobs WHERE stored_name = ?",
            )
            .bind(now)
            .bind(stored)
            .execute(&mut *tx)
            .await?;
            sqlx::query("DELETE FROM sealed_blobs WHERE stored_name = ?")
                .bind(stored)
                .execute(&mut *tx)
                .await?;
        }
        sqlx::query(
            "DELETE FROM lost_sealed_blobs WHERE NOT EXISTS
                 (SELECT 1 FROM attachments a WHERE a.sha256 = lost_sealed_blobs.sha256)",
        )
        .execute(&mut *tx)
        .await?;
        let restored = picked_names(&mut tx, SET_ASIDE, |row| named_by(&keys, row)).await?;
        for stored in &restored {
            sqlx::query(
                "INSERT OR IGNORE INTO sealed_blobs
                     (sha256, suffix, stored_name, stored_size, stored_sha256)
                 SELECT sha256, suffix, stored_name, stored_size, stored_sha256
                 FROM lost_sealed_blobs WHERE stored_name = ?",
            )
            .bind(stored)
            .execute(&mut *tx)
            .await?;
            sqlx::query("DELETE FROM lost_sealed_blobs WHERE stored_name = ?")
                .bind(stored)
                .execute(&mut *tx)
                .await?;
        }
        tx.commit().await?;
        Ok(LedgerReconcile {
            lost: lost.len(),
            restored: restored.len(),
        })
    }

    /// How many attachments have a set-aside sealed blob, and when the latest was set aside.
    pub(crate) async fn lost_sealed_blobs(&self) -> anyhow::Result<(i64, Option<i64>)> {
        Ok(sqlx::query_as(
            "SELECT COUNT(DISTINCT sha256), MAX(lost_at) FROM lost_sealed_blobs l
             WHERE EXISTS (SELECT 1 FROM attachments a WHERE a.sha256 = l.sha256)",
        )
        .fetch_one(&self.pool)
        .await?)
    }
}
