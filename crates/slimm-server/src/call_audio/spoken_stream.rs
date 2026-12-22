// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! "hey space, pause stream" and "play stream": a spoken command presses the
//! play/pause control of the bot whose watch session the speaker's call is
//! synced to, through the route the call dock's own button uses, so the same
//! checks apply. A refusal of any kind leaves no trace: no post, no event.

use super::AcceptedSegment;
use super::commands::StreamAction;
use crate::bot_ui::UiEntry;
use crate::http::AppState;
use crate::permissions::Permissions;
use crate::store::now_ms;
use crate::watch_player::WatchPlayer;

static PRESSING: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

/// Presses the control when the stream is in the state the command changes; says nothing otherwise.
pub async fn act(state: &AppState, segment: &AcceptedSegment, action: StreamAction) {
    match try_act(state, segment, action).await {
        Ok(Some(entry)) => tracing::debug!(entry, "a spoken command pressed a stream control"),
        Ok(None) => {}
        Err(err) => tracing::warn!(%err, "could not act on a spoken stream command"),
    }
}

async fn try_act(
    state: &AppState,
    segment: &AcceptedSegment,
    action: StreamAction,
) -> anyhow::Result<Option<String>> {
    let (channel, user) = (segment.channel, segment.user_id);
    // One press at a time, so two lines handled together cannot both pass the check below.
    let _one_at_a_time = PRESSING.lock().await;
    let Some(session) = state.store.watch_session(channel, now_ms()).await? else {
        return Ok(None);
    };
    if session.playing != (action == StreamAction::Pause) {
        return Ok(None);
    }
    let caller = state.store.permissions_in_channel(user, channel).await?;
    if !caller.contains(Permissions::VIEW_CHANNEL) {
        return Ok(None);
    }
    let offered = state.store.visible_bot_ui(channel, caller).await?;
    let hidden = session
        .player
        .as_deref()
        .and_then(|raw| serde_json::from_str::<WatchPlayer>(raw).ok())
        .map(|p| p.hidden_control_ids)
        .unwrap_or_default();
    let controls = offered
        .into_iter()
        .find(|bot| bot.bot_user_id == session.bot_user_id)
        .map(|bot| bot.call_controls)
        .unwrap_or_default();
    let Some(entry) = play_pause_control(&controls, &hidden) else {
        return Ok(None);
    };
    let bot = (channel, session.bot_user_id);
    // The control is a toggle and the session still says what it did before this press was reported back.
    let reported = (session.bot_user_id, channel);
    if state
        .store
        .control_pressed_since(reported, &entry, session.sampled_at)
        .await?
    {
        return Ok(None);
    }
    let pressed = crate::http::use_call_control(state, user, bot, &entry).await;
    Ok(pressed.ok().map(|_| entry))
}

/// The one plain button a bot shows as play or pause; none or several is ambiguous, so none.
fn play_pause_control(controls: &[UiEntry], hidden: &[String]) -> Option<String> {
    let mut found = controls.iter().filter(|c| {
        matches!(c.icon.as_deref(), Some("play" | "pause"))
            && c.options.is_empty()
            && !hidden.contains(&c.id)
    });
    match (found.next(), found.next()) {
        (Some(only), None) => Some(only.id.clone()),
        _ => None,
    }
}

#[cfg(test)]
mod tests;
