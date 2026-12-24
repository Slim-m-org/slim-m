// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The log rows of thread changes that no route of this server's carried.

use serde_json::{Map, Value};

use super::{bounded, clip};
use crate::http::AppState;
use crate::ids::{ChannelId, UserId};

/// Writes down what a bot changed of a thread, which through the Discord-compatible API it does
/// without a route of this server's. Never fails the change.
pub(crate) async fn thread_was_edited(
    state: &AppState,
    (actor, thread): (UserId, ChannelId),
    action: &'static str,
    (name, fields): (Option<&str>, Vec<&str>),
) {
    if fields.is_empty() {
        return;
    }
    let mut detail = Map::new();
    detail.insert("fields".into(), Value::from(fields));
    if let Some(name) = name {
        detail.insert("name".into(), Value::from(clip(name)));
    }
    let (target, detail) = (thread.to_string(), bounded(detail));
    let stored = state
        .store
        .record_admin_change(actor, action, Some(&target), &detail);
    if let Err(error) = stored.await {
        tracing::error!(%error, action, "could not record an admin change");
    }
}
