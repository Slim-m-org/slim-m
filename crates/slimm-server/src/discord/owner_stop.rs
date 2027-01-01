// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! `/move stop`: the owner of the Discord server takes back what they agreed to. A bot can hold a
//! line for the copy and one for the sync, and only one of them hears it, so either ends both.

use slimm_discord_reader::OnStop;

use crate::state::AppState;

pub(super) fn on_stop(state: &AppState) -> OnStop {
    let state = state.clone();
    Box::new(move |guild, was_known| {
        let state = state.clone();
        Box::pin(async move {
            let guild = guild as i64;
            let (copy, link) = tokio::join!(
                state
                    .discord_imports
                    .owner_stopped(&state, guild, was_known),
                state.discord_links.owner_stopped(&state, guild),
            );
            match (copy, link) {
                (Some(copy), Some(link)) => Some(copy || link),
                // What was open is over; the other one never came as far as an agreement.
                (_, Some(true)) | (Some(true), _) => Some(true),
                _ => None,
            }
        })
    })
}
