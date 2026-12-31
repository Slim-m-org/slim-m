// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The background jobs that delete, send or post for the Space.
//!
//! While it is read only, what deletes by a promised date keeps running and what sends or posts
//! rests. A new job belongs in one of the two; what only keeps the server healthy or serves
//! exports stays in [`crate::run`].

use crate::config::Config;
use crate::state::AppState;
use crate::{
    admin_alerts, discord, http, join_notice, push, smaller, soundboard, sweeps, video_sizes,
    voice_session_sweeps, voice_transcripts,
};

/// Retention, erasure and expiry: a promise to members, so read only does not stop them.
pub(crate) fn spawn_promised_deletions(state: &AppState) {
    let store = &state.store;
    sweeps::spawn_token_sweep(state.clone());
    sweeps::spawn_message_retention_sweep(store.clone(), state.media.clone(), state.hub.clone());
    sweeps::spawn_attachment_sweep(store.clone(), state.media.clone());
    sweeps::spawn_canvas_op_sweep(store.clone());
    sweeps::spawn_transcript_retention_sweep(store.clone());
    voice_session_sweeps::spawn_retention_sweep(store.clone());
    sweeps::spawn_call_history_sweep(store.clone());
    http::dock::spawn_purge_sweep(state.clone());
    http::trial_accounts::spawn_sweep(state.clone());
}

/// Starts the rest, unless the Space is read only. The value returned is kept for as long as it serves.
pub(crate) fn spawn_unless_read_only(
    state: &AppState,
    config: &Config,
) -> Option<http::EventConsumer> {
    if state.hub.is_read_only() {
        return None;
    }
    let (store, hub, voice) = (&state.store, &state.hub, &state.voice);
    soundboard::starter::spawn_seed(store.clone(), state.media.clone());
    sweeps::spawn_afk_sweep(state.clone());
    sweeps::spawn_room_sweep(store.clone(), voice.clone(), hub.clone());
    sweeps::spawn_ring_sweep(
        voice.clone(),
        hub.clone(),
        store.clone(),
        state.push.clone(),
    );
    sweeps::spawn_poll_end_sweep(store.clone(), hub.clone());
    discord::import::spawn_resume(state.clone());
    smaller::spawn_smaller_files(state.clone());
    discord::link::spawn_resume(state.clone());
    admin_alerts::spawn_monitor(
        state.clone(),
        admin_alerts::MonitorSettings::from_config(config),
    );
    http::module_schedule::spawn_sweep(state.clone());
    http::module_timers::spawn_sweep(state.clone());
    http::scene_refresh::spawn_sweep(state.clone());
    http::module_rooms::spawn_sweep(state.clone());
    http::web_app_messages::spawn_sweep(state.clone());
    push::registration::spawn_relay_registration(&state.push, store.clone());
    push::outbox::spawn_waiting_pushes(state.clone());
    join_notice::spawn_sweep(state);
    voice_transcripts::spawn_voice_transcript_sweep(state.clone());
    video_sizes::spawn_video_size_walk(store.clone(), state.media.clone());
    Some(http::spawn_module_events(state.clone()))
}
