// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! One-shot timers a module sets from its own answer (`"run_after"`, docs/
//! modules/building-modules.md): the host runs one of the module's commands
//! once, no sooner than [`MIN_DELAY_MS`] later, as the module's own principal.
//! Schedules answer "every N minutes"; this answers "at the end of this
//! phase". It needs the same approved `schedule` capability. A timer keeps the
//! channel it was armed from only when whoever started that run may view and
//! send there; it then posts into that channel as the module's principal.

use std::time::Duration;

use serde::Deserialize;
use serde_json::Value;

use super::AppState;
use super::module_host::{background_surface, schedule_approved, scheduled_surface};
use super::module_run::{RunContext, RunKind, RunRequest, run_installed};
use super::module_schedule::principal_may_act;
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{DueTimer, InstalledModule, TimerSpec, now_ms};

/// A timer fires no sooner than this after it was asked for, whatever the module wrote.
pub(crate) const MIN_DELAY_MS: i64 = 10_000;
const MAX_DELAY_MS: i64 = 7 * 24 * 60 * 60_000;
const MAX_PENDING: i64 = 32;
const MAX_KEY_BYTES: usize = 64;
const MAX_INPUT_BYTES: usize = 4096;
const SWEEP_EVERY: Duration = Duration::from_secs(5);
const BATCH: i64 = 16;

#[derive(Deserialize)]
struct RunAfter {
    command: String,
    #[serde(default)]
    after_ms: Option<i64>,
    #[serde(default)]
    key: String,
    #[serde(default)]
    input: String,
    #[serde(default)]
    cancel: bool,
}

/// Acts on the `run_after` in an answer the module just gave. Anything the
/// host will not honour is dropped with a log line: the answer itself stands.
pub(super) async fn apply(
    state: &AppState,
    module: &InstalledModule,
    request: &RunRequest<'_>,
    answer: &[u8],
) {
    if !String::from_utf8_lossy(answer).contains("\"run_after\"") {
        return;
    }
    let Ok(Value::Object(mut wire)) = serde_json::from_slice::<Value>(answer) else {
        return;
    };
    if wire.get("ok") != Some(&Value::Bool(true)) {
        return;
    }
    let Some(asked) = wire
        .remove("run_after")
        .and_then(|v| serde_json::from_value::<RunAfter>(v).ok())
    else {
        return;
    };
    if let Some(reason) = refusal(module, &asked) {
        tracing::info!(module = %module.id, reason, "module timer refused");
        return;
    }
    let outcome = if asked.cancel {
        state
            .store
            .cancel_module_timer(&module.id, &asked.command, &asked.key)
            .await
            .map(|_| true)
    } else {
        let delay = asked
            .after_ms
            .unwrap_or(0)
            .clamp(MIN_DELAY_MS, MAX_DELAY_MS);
        let timer = TimerSpec {
            command: &asked.command,
            key: &asked.key,
            input: &asked.input,
            channel_id: postable_channel(state, request).await,
            run_at: now_ms() + delay,
            armed_by: armed_by(module, request),
        };
        state
            .store
            .set_module_timer(&module.id, &timer, MAX_PENDING)
            .await
    };
    match outcome {
        Ok(true) => {}
        Ok(false) => tracing::info!(module = %module.id, "module timer refused: too many pending"),
        Err(err) => tracing::warn!(%err, module = %module.id, "could not store a module timer"),
    }
}

/// The member a run is for: who caused it, else who asked for it unless that is the module
/// itself. A timer's own run carries its member on to the next timer.
fn armed_by(module: &InstalledModule, request: &RunRequest<'_>) -> Option<UserId> {
    let asker = Some(request.caller).filter(|caller| module.bot_user_id != Some(*caller));
    request.member.or(asker)
}

/// The run's channel, when its caller may view and send there; the timer later posts as the principal.
async fn postable_channel(state: &AppState, request: &RunRequest<'_>) -> Option<ChannelId> {
    let channel = request.context.channel?;
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    match state
        .store
        .has_permission(request.caller, channel, needed)
        .await
    {
        Ok(true) => Some(channel),
        Ok(false) => None,
        Err(err) => {
            tracing::warn!(%err, "could not check a timer's channel; storing it without one");
            None
        }
    }
}

fn refusal(module: &InstalledModule, asked: &RunAfter) -> Option<&'static str> {
    if module.bot_user_id.is_none() || !schedule_approved(module) {
        return Some("the schedule capability is not approved");
    }
    if !declares_command(module, &asked.command) {
        return Some("the module declares no such command");
    }
    if asked.key.len() > MAX_KEY_BYTES || asked.input.len() > MAX_INPUT_BYTES {
        return Some("the key or input is too long");
    }
    None
}

fn declares_command(module: &InstalledModule, command: &str) -> bool {
    module
        .extension_points
        .iter()
        .any(|e| e.kind == "command" && e.name == command)
}

pub(crate) fn spawn_sweep(state: AppState) {
    use crate::sweeps::{Ticks, due_at, spawn_when_due};
    let ticks = Ticks::after(SWEEP_EVERY, SWEEP_EVERY);
    let alarm = state.store.alarms.module_timer.clone();
    let store = state.store.clone();
    let due = move || {
        let store = store.clone();
        async move { due_at(store.next_module_timer_at().await) }
    };
    spawn_when_due(ticks, alarm, due, move || {
        let state = state.clone();
        async move {
            match run_due(&state, now_ms()).await {
                Ok(0) => {}
                Ok(count) => tracing::debug!(count, "ran module timers"),
                Err(err) => tracing::warn!(error = %err, "module timer sweep failed"),
            }
        }
    });
}

/// Runs every timer due at `now` once, one at a time; returns how many ran.
///
/// Each timer is claimed just before its run, so it runs at most once: a failed run, a restart
/// mid-run, and a timer whose module is disabled or gone are not retried. A timer not yet claimed
/// when an error stops the sweep stays stored for the next one.
pub async fn run_due(state: &AppState, now: i64) -> anyhow::Result<usize> {
    let mut ran = 0;
    for listed in state.store.due_module_timers(now, BATCH).await? {
        let Some(timer) = state.store.claim_module_timer(&listed, now).await? else {
            continue;
        };
        match run_claimed(state, &timer).await {
            Ok(true) => ran += 1,
            Ok(false) => {}
            Err(err) => {
                if let Err(release) = state.store.release_module_timer(&timer).await {
                    tracing::warn!(%release, module = %timer.module_id, "could not put a module timer back");
                }
                return Err(err);
            }
        }
    }
    Ok(ran)
}

/// Runs one claimed timer; `false` when its module can no longer run it.
async fn run_claimed(state: &AppState, timer: &DueTimer) -> anyhow::Result<bool> {
    let Some(module) = state.store.installed_module(&timer.module_id).await? else {
        return Ok(false);
    };
    let Some(bot) = module.bot_user_id else {
        return Ok(false);
    };
    if !module.enabled || !schedule_approved(&module) || !declares_command(&module, &timer.command)
    {
        return Ok(false);
    }
    if !principal_may_act(state, bot).await? {
        return Ok(false);
    }
    let surface = match timer.channel_id {
        Some(channel) => {
            if state.store.channel(channel).await?.is_none() {
                tracing::info!(module = %module.id, "module timer dropped: its channel is gone");
                return Ok(false);
            }
            scheduled_surface(state, &module, bot, channel)
        }
        None => background_surface(state, &module, bot),
    };
    let request = RunRequest {
        caller: bot,
        command: &timer.command,
        input: &timer.input,
        kind: RunKind::Background,
        context: RunContext {
            channel: timer.channel_id,
            voice_channel: None,
        },
        member: timer.armed_by,
    };
    match run_installed(state, &module, &request, surface).await {
        Ok(outcome) if outcome.ok => {}
        Ok(outcome) => {
            tracing::info!(module = %module.id, command = %timer.command, error = %outcome.payload, "module timer run failed");
        }
        Err(_) => {
            tracing::warn!(module = %module.id, command = %timer.command, "module timer run refused")
        }
    }
    Ok(true)
}
