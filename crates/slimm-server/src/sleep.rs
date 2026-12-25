// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ending by itself when nobody needs the server, for a machine that starts it again on demand.
//!
//! Off unless `SLIMM_CONTROL_SOCKET` is set. The messages, the order of the steps and what is kept
//! awake for are in docs/internals.md, "Sleeping between visits".

mod awake;
mod control;
mod door;
mod due;
#[cfg(test)]
mod examples;
mod listening;
mod memory;
mod note;
pub(crate) mod parking;
pub(crate) mod visit;
pub(crate) mod work;

use std::path::PathBuf;
use std::sync::OnceLock;
use std::time::Duration;

use anyhow::Context;
use tokio::sync::watch;

pub(crate) use control::ControlSocket;
use door::Doorbell;
pub(crate) use door::{Door, Next};
pub use due::next_due;
pub(crate) use listening::{handed_down, handed_down_control, listener};
use note::Note;
use parking::Standing;

use crate::config::Config;
use crate::http::LinkedServices;
use crate::state::AppState;
use crate::store::{SweepStatus, now_ms};

/// When this process started after a sleep, if it did.
static WOKE_AT: OnceLock<i64> = OnceLock::new();

/// What the server of before the sleep left for this one.
pub(crate) struct Left(Option<(Note, Vec<Standing>)>);

/// Starts the quiet clock and takes away the note of the sleep that just ended.
pub(crate) fn begin(config: &Config) -> anyhow::Result<Left> {
    let note = note::take(&config.database_path).context("taking the note of the last sleep")?;
    work::begin(note.is_some());
    parking::begin(
        config.space_run,
        note.as_ref().and_then(|(note, _)| note.sleep),
        note.as_ref().and_then(|(note, _)| note.published),
    );
    if note.is_some() {
        let _ = WOKE_AT.set(now_ms());
        tracing::info!("woke from sleep");
    }
    Ok(Left(note))
}

/// `delay` before the first look at what is overdue, or none after a sleep: then the server may
/// have been started for that very thing, and it is not in a loop of crashes.
pub(crate) fn unless_woken(delay: Duration) -> Duration {
    match WOKE_AT.get() {
        Some(_) => Duration::ZERO,
        None => delay,
    }
}

/// Puts back what only memory held when the server fell asleep.
pub(crate) async fn restore(state: &AppState, config: &Config, left: Left) {
    memory::restore(state, &config.database_path);
    let Some((note, parked)) = left.0 else {
        return;
    };
    if let Some(head) = note.moderation_head {
        state.hub.go_on_from_moderation_head(head);
    }
    crate::http::ws::parked::expect(state, parked).await;
}

/// `recorded` as if every sweep had run when the server woke: it could not have run before that.
pub(crate) fn excuse_the_sleep(mut recorded: Vec<SweepStatus>) -> Vec<SweepStatus> {
    if let Some(woke_at) = WOKE_AT.get() {
        for sweep in &mut recorded {
            sweep.last_run_at = sweep.last_run_at.max(*woke_at);
        }
    }
    recorded
}

/// The end of the accept loop's side: resolves once everything is written down and answered.
pub(crate) struct Sleeper(watch::Receiver<bool>);

impl Sleeper {
    pub(crate) async fn finished(mut self) {
        // An error means the control task is gone, and then nothing is left to wait for.
        let _ = self.0.wait_for(|is_asleep| *is_asleep).await;
    }
}

/// Answers on the control socket, `handed_down` or opened here; the door that never rings when it
/// is off. For whoever asks, the first answer means that the server is ready.
pub(crate) fn listen(
    state: &AppState,
    config: &Config,
    (handed_down, links): (Option<ControlSocket>, LinkedServices),
) -> anyhow::Result<(Door, Sleeper)> {
    let (is_asleep, asleep) = watch::channel(false);
    let socket = match (handed_down, &config.control_socket) {
        (Some(socket), _) => socket,
        (None, Some(path)) => ControlSocket::bind(&PathBuf::from(path))
            .with_context(|| format!("opening the control socket {path}"))?,
        (None, None) => return Ok((Door::shut(), Sleeper(asleep))),
    };
    let (bell, door) = door::pair();
    control::spawn(control::Control {
        state: state.clone(),
        links,
        database_path: config.database_path.clone(),
        socket,
        bell,
        is_asleep,
    });
    Ok((door, Sleeper(asleep)))
}
