// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The background jobs that delete, send or post for the Space. They all rest while it is read
//! only, so a new one of that kind belongs here; what only keeps the server healthy or serves
//! exports stays in [`crate::run`].

use crate::config::Config;
use crate::state::AppState;
use crate::{
    admin_alerts, discord, http, push, soundboard, sweeps, voice_session_sweeps, voice_transcripts,
};

/// Starts them, unless the Space is read only. The value returned is kept for as long as it serves.
pub(crate) fn spawn_unless_read_only(
    state: &AppState,
    config: &Config,
) -> Option<http::EventConsumer> {
    if state.hub.is_read_only() {
        return None;
    }
    let (store, hub, voice) = (&state.store, &state.hub, &state.voice);
    sweeps::spawn_attachment_sweep(store.clone(), state.media.clone());
    sweeps::spawn_canvas_op_sweep(store.clone());
    soundboard::starter::spawn_seed(store.clone(), state.media.clone());
    sweeps::spawn_afk_sweep(store.clone(), voice.clone(), hub.clone());
    voice_session_sweeps::spawn_retention_sweep(store.clone());
    sweeps::spawn_call_history_sweep(store.clone());
    sweeps::spawn_room_sweep(store.clone(), voice.clone(), hub.clone());
    sweeps::spawn_ring_sweep(
        voice.clone(),
        hub.clone(),
        store.clone(),
        state.push.clone(),
    );
    sweeps::spawn_message_retention_sweep(store.clone(), state.media.clone(), hub.clone());
    sweeps::spawn_transcript_retention_sweep(store.clone());
    sweeps::spawn_poll_end_sweep(store.clone(), hub.clone());
    discord::import::spawn_resume(state.clone());
    admin_alerts::spawn_monitor(
        state.clone(),
        admin_alerts::MonitorSettings::from_config(config),
    );
    http::module_schedule::spawn_sweep(state.clone());
    http::dock::spawn_purge_sweep(state.clone());
    http::module_timers::spawn_sweep(state.clone());
    http::scene_refresh::spawn_sweep(state.clone());
    http::module_rooms::spawn_sweep(state.clone());
    http::web_app_messages::spawn_sweep(state.clone());
    http::trial_accounts::spawn_sweep(state.clone());
    push::outbox::spawn_waiting_pushes(state.clone());
    voice_transcripts::spawn_voice_transcript_sweep(state.clone());
    Some(http::spawn_module_events(state.clone()))
}
