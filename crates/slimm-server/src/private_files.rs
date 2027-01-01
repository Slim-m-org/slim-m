// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Files a bot uploaded for a private answer: only the person who got it may fetch them beside
//! the bot, and they go away with the answer (decision 0037). And the other way round, files a
//! person gave a bot in a form, for a quarter of an hour (decision 0083).
//!
//! Fetch only: nothing here is part of `may_link`, so seeing one never lets anyone post it.

use std::time::Duration;

use crate::form_files::FormFile;
use crate::ids::UserId;
use crate::permissions::Permissions;
use crate::state::AppState;
use crate::store::now_ms;

/// How long after an answer ran out its files may still be stored.
const EVERY: Duration = Duration::from_secs(30);

/// The name of a file an answer shows to `person`, or that `person` is a bot and was given in a
/// form, who may fetch it for that. A failed lookup grants nothing.
pub(crate) async fn name_for(state: &AppState, person: UserId, id: &str) -> Option<String> {
    let held = state.hub.private_messages();
    for (channel, name) in held.file_for(person, id, now_ms()) {
        let needed = Permissions::VIEW_CHANNEL;
        let sees = state.store.has_permission(person, channel, needed).await;
        if sees.unwrap_or(false) {
            return Some(name);
        }
    }
    let given = given_in_form(state, person, id, |_| true).await;
    given.map(|file| file.name)
}

/// The file `bot` was given in a form, while it still has the sign-in, the place in the Space and
/// the channel it had then. A failed lookup grants nothing.
pub(crate) async fn given_in_form(
    state: &AppState,
    bot: UserId,
    id: &str,
    is_meant: impl Fn(&FormFile) -> bool,
) -> Option<FormFile> {
    let mut given = state.hub.form_files().given_to(bot, id, now_ms());
    given.retain(is_meant);
    if given.is_empty() {
        return None;
    }
    let store = &state.store;
    let session = store.live_bot_session(bot).await.ok()??.session_id;
    if !store.is_member(bot).await.unwrap_or(false) {
        return None;
    }
    for file in given.into_iter().filter(|file| file.session == session) {
        let needed = Permissions::VIEW_CHANNEL;
        let sees = store.has_permission(bot, file.channel, needed).await;
        if sees.unwrap_or(false) {
            return Some(file);
        }
    }
    None
}

pub(crate) fn spawn_release(state: AppState) {
    crate::blocking::detached(async move {
        let held = state.hub.private_messages();
        loop {
            let _ = tokio::time::timeout(EVERY, held.file_ended()).await;
            let _pass = crate::sleep::work::pass().await;
            release_private_files(&state).await;
        }
    });
}

/// Deletes the files whose answers or forms are over, unless something else has them too. What fails here
/// is an upload on no message, which the orphan sweep takes within a day.
pub async fn release_private_files(state: &AppState) {
    let answers = state.hub.private_messages().take_ended(now_ms());
    let forms = state.hub.form_files().take_ended(now_ms());
    for file in answers.into_iter().chain(forms) {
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
            Err(err) => tracing::warn!(error = %err, "could not delete a private file"),
        }
    }
}
