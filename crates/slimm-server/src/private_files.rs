// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files a bot uploaded for a private answer: only the person who got it may fetch them beside
//! the bot, and they go away with the answer (decision 0037).
//!
//! Fetch only: nothing here is part of `may_link`, so seeing one never lets anyone post it.

use std::time::Duration;

use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::state::AppState;
use crate::store::now_ms;

/// How long after an answer ran out its files may still be stored.
const EVERY: Duration = Duration::from_secs(30);

/// The name of a file an answer shows to `person`, who may fetch it for that. A failed lookup
/// grants nothing.
pub(crate) async fn name_for(state: &AppState, person: UserId, id: &str) -> Option<String> {
    let held = state.hub.private_messages();
    for (channel, name) in held.file_for(person, id, now_ms()) {
        let needed = Permissions::VIEW_CHANNEL;
        let sees = state.store.has_permission(person, channel, needed).await;
        if sees.unwrap_or(false) {
            return Some(name);
        }
    }
    None
}

pub(crate) fn spawn_release(state: AppState) {
    tokio::spawn(async move {
        let held = state.hub.private_messages();
        loop {
            let _ = tokio::time::timeout(EVERY, held.file_ended()).await;
            release_private_files(&state).await;
        }
    });
}

/// Deletes the files whose answers are gone, unless something else has them too. What fails here
/// is an upload on no message, which the orphan sweep takes within a day.
pub async fn release_private_files(state: &AppState) {
    for file in state.hub.private_messages().take_ended(now_ms()) {
        let Some(sha256) = crate::media::from_hex(&file.id) else {
            continue;
        };
        let store = &state.store;
        match store
            .release_private_file(&sha256, file.bot, (file.uploaded_by, file.kept_until))
            .await
        {
            Ok(true) => crate::blobs::release(store, &state.media, &file.id).await,
            Ok(false) => {}
            Err(err) => tracing::warn!(error = %err, "could not delete a private answer's file"),
        }
    }
}
