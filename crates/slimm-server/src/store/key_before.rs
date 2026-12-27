// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The data key before a change, kept sealed under the new one while media files still need it
//! (`crate::blob_rekey`).

use anyhow::Context;
use zeroize::Zeroizing;

use super::Store;
use crate::data_key::source::Probe;
use crate::data_key::{DataKey, parse_key};

const KEY_BEFORE_META: &str = "data_key_before";
const SEALED: &str = "before1:";

impl Store {
    /// The key before the store's own, while files may still be under it.
    pub(crate) async fn key_before(&self) -> anyhow::Result<Option<DataKey>> {
        let Some(sealed) = self.meta_get(KEY_BEFORE_META).await? else {
            return Ok(None);
        };
        Ok(opened(&self.data_key, &sealed))
    }

    /// What `key` makes of the record: opening it proves the key, and that the files still under
    /// the one before can be read with it.
    pub(crate) async fn probe_key_before(&self, key: &DataKey) -> anyhow::Result<Probe> {
        let sealed = self.meta_get(KEY_BEFORE_META).await?;
        Ok(match sealed {
            None => Probe::NoRows,
            Some(sealed) if opened(key, &sealed).is_some() => Probe::Opens,
            Some(_) => Probe::Fails,
        })
    }

    /// Records the store's own key as the one before `new`.
    pub(super) async fn note_key_before(&self, new: &DataKey) -> anyhow::Result<()> {
        let own = Zeroizing::new(self.data_key.to_base64());
        let sealed = new.seal_prefixed(SEALED, KEY_BEFORE_META, &own)?;
        self.meta_set(KEY_BEFORE_META, &sealed).await
    }

    pub(crate) async fn forget_key_before(&self) -> anyhow::Result<()> {
        sqlx::query("DELETE FROM server_meta WHERE key = ?")
            .bind(KEY_BEFORE_META)
            .execute(&self.writer)
            .await
            .context("forgetting the data key before")?;
        Ok(())
    }
}

fn opened(key: &DataKey, sealed: &str) -> Option<DataKey> {
    let text = key.open_prefixed(SEALED, KEY_BEFORE_META, sealed).ok()?;
    parse_key(&Zeroizing::new(text)).ok()
}
