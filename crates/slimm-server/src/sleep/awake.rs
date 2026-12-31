// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Why the server must not end now.

use super::work;
use crate::state::AppState;
use crate::store::discord_import::ImportState;

/// Every reason to stay, each a word a supervisor may show; empty when there is none.
pub(super) async fn reasons(
    state: &AppState,
    terms: work::Terms,
) -> anyhow::Result<Vec<&'static str>> {
    // The backlog before the counts: an event taken off it is counted by then.
    let has_events = state.hub.durable_backlog() > 0;
    let mut because = work::counts(terms).because;
    let mut add = |is_so: bool, what| {
        if is_so && !because.contains(&what) {
            because.push(what);
        }
    };
    add(has_events || state.dock.has_queued_events(), "modules");
    let is_ringing = !state.voice.rings().is_empty();
    // The second also when its apps have yet to show that they are there, as after a restart.
    let is_calling = !state.voice.calls().is_empty() || !state.voice.encrypted_calls().is_empty();
    add(is_ringing || is_calling, "calls");
    // Neither is worked on while the Space is read only.
    if !state.hub.is_read_only() {
        let launches = state.store.removable_web_app_messages().await?;
        add(!launches.is_empty(), "web_apps");
        // Also between two tries to reach Discord, when no task of the copy is under way.
        let copy = state.store.latest_discord_import().await?;
        let is_copying = copy.is_some_and(|copy| copy.state == ImportState::Running);
        add(is_copying, "discord_import");
        let is_in_step = state.discord_links.keeps_awake(state).await?;
        add(is_in_step, "discord_link");
    }
    Ok(because)
}
