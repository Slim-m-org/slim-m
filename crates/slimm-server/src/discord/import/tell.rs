// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Tells the owner of the Space that a copy is done, or cannot go on without them. It takes
//! hours, so they are rarely looking.

use uuid::Uuid;

use crate::hub::Event;
use crate::push::AdminAlertPush;
use crate::state::AppState;
use crate::store::discord_import::{ImportState, Origin, Phase};

/// Nothing for a copy that goes on, or that somebody here stopped.
fn words(
    origin: Origin,
    (state, phase): (ImportState, Phase),
    has_problem: bool,
    name: &str,
) -> Option<AdminAlertPush> {
    let name = if name.is_empty() { "your server" } else { name };
    let (title, body) = match state {
        ImportState::Done => (
            "Your server is here",
            format!("The copy of {name} is done. Open the Space settings to invite your people."),
        ),
        ImportState::Paused if has_problem => (
            "The copy from Discord has paused",
            format!("Nothing of {name} is lost. Open the Space settings to see why."),
        ),
        ImportState::Failed if phase == Phase::Agreement => (
            "Nothing was copied from Discord",
            format!(
                "The copy of {name} ended before it began. Open the Space settings to see why."
            ),
        ),
        ImportState::Failed => (
            "The copy from Discord has ended",
            format!("What is here of {name} stays. Open the Space settings to see why."),
        ),
        _ => return None,
    };
    let title = title.to_owned();
    let (title, body) = (origin.told(&title), origin.told(&body));
    Some(AdminAlertPush { title, body })
}

/// An open app of the owner looks at the copy again, and so may the host; nobody else hears of it.
pub(super) fn open_apps(state: &AppState) {
    state.discord_imports.ask_host_again();
    state.hub.publish(Event::ImportChanged);
}

/// The open apps, and by a push whoever is not looking. By itself, because whoever notices that a copy stopped is often stopped along with it.
pub(super) fn owner(state: &AppState, id: Uuid) {
    open_apps(state);
    let state = state.clone();
    crate::sleep::work::spawn("pushes", async move {
        if let Err(err) = tell(&state, id).await {
            tracing::warn!(error = %err, "the owner was not told how a Discord import went");
        }
    });
}

async fn tell(state: &AppState, id: Uuid) -> anyhow::Result<()> {
    let store = &state.store;
    let (Some(import), Some(owner)) = (store.discord_import(id).await?, store.space_owner().await?)
    else {
        return Ok(());
    };
    if let Some(push) = words(
        import.origin,
        (import.state, import.phase),
        import.problem.is_some(),
        &import.guild_name,
    ) {
        state
            .push
            .notify_admin_alert(store.clone(), vec![owner], push);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_what_happened_without_the_owner_is_told() {
        let title = |state, has_problem| {
            words(
                Origin::Discord,
                (state, Phase::History),
                has_problem,
                "Harbour",
            )
            .map(|w| w.title)
        };
        assert_eq!(
            title(ImportState::Done, false).as_deref(),
            Some("Your server is here")
        );
        assert!(title(ImportState::Paused, true).is_some());
        assert!(title(ImportState::Failed, true).is_some());
        let unbegun = words(
            Origin::Slack,
            (ImportState::Failed, Phase::Agreement),
            true,
            "",
        );
        assert_eq!(unbegun.unwrap().title, "Nothing was copied from Slack");
        assert_eq!(title(ImportState::Paused, false), None, "paused by hand");
        assert_eq!(title(ImportState::Running, false), None);
        assert_eq!(title(ImportState::Cancelled, false), None);
    }
}
