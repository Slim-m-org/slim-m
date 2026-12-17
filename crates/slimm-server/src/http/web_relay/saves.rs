// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! A page's `load` and `save` frames: one small value per member and module, never shown to anyone else.

use serde_json::Value;

use super::frames;
use super::tickets::Grant;
use crate::store::{MAX_WEB_APP_SAVE_BYTES, Store};

/// The `saved` answer to a `load`. A failed read says so, or a page would take it for nothing saved
/// and write its defaults over what is there.
pub(super) async fn load(store: &Store, grant: &Grant) -> String {
    match store.web_app_save(&grant.module_id, grant.user).await {
        Ok(text) => {
            let value = text.and_then(|t| serde_json::from_str(&t).ok());
            frames::saved(&value.unwrap_or(Value::Null))
        }
        Err(err) => {
            tracing::warn!(error = %err, module = %grant.module_id, "could not read a web app save");
            frames::stored(false)
        }
    }
}

/// Keeps `value`, or forgets it when it is null, and answers `stored`.
pub(super) async fn save(store: &Store, grant: &Grant, value: &Value) -> String {
    let text = (!value.is_null()).then(|| value.to_string());
    if text
        .as_ref()
        .is_some_and(|t| t.len() > MAX_WEB_APP_SAVE_BYTES)
    {
        return frames::stored(false);
    }
    let kept = store
        .set_web_app_save(&grant.module_id, grant.user, text.as_deref())
        .await
        .unwrap_or_else(|err| {
            tracing::warn!(error = %err, module = %grant.module_id, "could not keep a web app save");
            false
        });
    frames::stored(kept)
}
