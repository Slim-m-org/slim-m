// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Whether the data key this process loaded may run over the sealed rows the database holds.
//!
//! A key that cannot open every sealed row stops the start, whichever source it came from, unless
//! the operator allows a new key with `SLIMM_DATA_KEY_ALLOW_NEW=1`. The allowance is recorded for
//! the key it was given to, so later starts with that key go ahead over the rows it could not open
//! while any other key is still refused; it is dropped once the key opens every sealed row.

use super::Store;
use crate::data_key::source::Probe;

const ALLOWED_META: &str = "data_key_allowed_new";
const ALLOWED_CONTEXT: &[u8] = b"slim-m data key allowed new v1";

/// How the loaded key stands against the sealed rows.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KeyAdmission {
    /// It opens every sealed row, or there are none.
    Opens,
    /// It does not, and the operator allowed it on this start.
    AllowedNow,
    /// It does not, and the operator allowed this same key on an earlier start.
    AllowedEarlier,
}

impl Store {
    /// Admits the loaded key for a server start and brings the blob ledger in line with it. Runs
    /// before anything is sealed or written under the key.
    pub async fn admit_data_key(&self, allow_new: bool) -> anyhow::Result<KeyAdmission> {
        let admission = self.judge_data_key(allow_new).await?;
        if allow_new && admission == KeyAdmission::Opens {
            tracing::warn!(
                "SLIMM_DATA_KEY_ALLOW_NEW is set but this key opens every sealed row; remove it, \
                 since while it is set a wrong key starts too"
            );
        }
        match admission {
            KeyAdmission::Opens => self.forget_allowed_key().await?,
            KeyAdmission::AllowedNow => self.meta_set(ALLOWED_META, &self.key_mark()).await?,
            KeyAdmission::AllowedEarlier => {}
        }
        let moved = self.reconcile_blob_ledger().await?;
        if moved.lost > 0 {
            tracing::warn!(
                lost = moved.lost,
                "sealed attachments this data key did not seal are set aside; their files are kept"
            );
        }
        if moved.restored > 0 {
            tracing::info!(
                restored = moved.restored,
                "sealed attachments set aside earlier opened with this data key and are back"
            );
        }
        Ok(admission)
    }

    /// Admits the loaded key for a command-line tool, which never allows a key the server has not.
    pub async fn admit_data_key_for_tool(&self) -> anyhow::Result<()> {
        self.judge_data_key(false).await.map(drop)
    }

    async fn judge_data_key(&self, allow_new: bool) -> anyhow::Result<KeyAdmission> {
        let failing: Vec<&str> = self
            .sealed_row_probes(&self.data_key)
            .await?
            .into_iter()
            .filter(|(_, probe)| *probe == Probe::Fails)
            .map(|(what, _)| what)
            .collect();
        if failing.is_empty() {
            return Ok(KeyAdmission::Opens);
        }
        if allow_new {
            return Ok(KeyAdmission::AllowedNow);
        }
        if self.meta_get(ALLOWED_META).await?.as_deref() == Some(self.key_mark().as_str()) {
            tracing::warn!(
                unopened = failing.join(", "),
                "the data key cannot open every sealed row; SLIMM_DATA_KEY_ALLOW_NEW allowed it before"
            );
            return Ok(KeyAdmission::AllowedEarlier);
        }
        let source = self.key_origin.as_deref().map_or_else(
            || "this process".to_owned(),
            |origin| origin.source.describe(),
        );
        anyhow::bail!(
            "the data key from {source} does not open the {} in this database. Restore the key \
             that sealed them. If it is gone, start the server once with \
             SLIMM_DATA_KEY_ALLOW_NEW=1: what this key cannot open stays unreadable, sealed \
             attachment files are kept in case that key turns up, and a sealed server identity is \
             replaced by a new one",
            failing.join(", ")
        )
    }

    async fn forget_allowed_key(&self) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM server_meta WHERE key = ?")
            .bind(ALLOWED_META)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// A one-way mark of the loaded key, recorded in place of the key when the operator allows it.
    fn key_mark(&self) -> String {
        crate::media::to_hex(&self.data_key.subkey(ALLOWED_CONTEXT))
    }
}
