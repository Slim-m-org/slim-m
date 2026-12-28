// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The `schedule` capability (owner decision 2026-10-14): the host runs a
//! module's declared commands on their intervals with nobody invoking them.
//!
//! A scheduled run needs three things an admin gave: `schedule` approved, a
//! channel chosen with `PUT /space/dock/modules/{id}/schedule-channel`, and
//! the module enabled. It runs as the module's own principal, which may post
//! only in that channel, and its posts carry the module's name. Run times are
//! stored, so a restart does not reset a long interval.

use axum::Router;
use axum::extract::{Path, State};
use axum::routing::put;
use serde::Deserialize;
use uuid::Uuid;

use super::AppState;
use super::dock::wire::InstalledModuleDto;
use super::error::ApiError;
use super::extract::{AuthedLimited, Json, WRITE, require_manage_server};
use super::module_host::{schedule_approved, scheduled_surface};
use super::module_run::{RunContext, RunKind, RunRequest, run_installed};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{InstalledModule, ModuleSchedule, ScheduleMove};

pub fn routes() -> Router<AppState> {
    Router::new().route(
        "/space/dock/modules/{id}/schedule-channel",
        put(set_schedule_channel),
    )
}

#[derive(Deserialize)]
struct ScheduleChannelRequest {
    channel_id: Option<String>,
}

/// Lets the module's principal post in the chosen channel and nowhere it was
/// let before; `null` stops scheduled runs.
async fn set_schedule_channel(
    State(state): State<AppState>,
    AuthedLimited(ctx): AuthedLimited<WRITE>,
    Path(id): Path<String>,
    Json(req): Json<ScheduleChannelRequest>,
) -> Result<Json<InstalledModuleDto>, ApiError> {
    require_manage_server(&state, ctx.user_id).await?;
    let module = state
        .store
        .installed_module(&id)
        .await?
        .ok_or(ApiError::NotFound("module not installed"))?;
    let bot = module
        .bot_user_id
        .filter(|_| schedule_approved(&module))
        .ok_or(ApiError::Conflict("the module's schedule is not approved"))?;
    let channel = match req.channel_id.as_deref() {
        None => None,
        Some(raw) => Some(text_channel(&state, ctx.user_id, raw).await?),
    };
    let post = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    match state
        .store
        .move_module_schedule_channel(&id, bot, channel, post)
        .await?
    {
        ScheduleMove::Moved => {}
        ScheduleMove::NotInstalled => return Err(ApiError::NotFound("module not installed")),
        ScheduleMove::Denied => {
            return Err(ApiError::Conflict(
                "the module's principal is denied posting in that channel",
            ));
        }
    }
    let updated = state
        .store
        .installed_module(&id)
        .await?
        .ok_or(ApiError::NotFound("module not installed"))?;
    Ok(Json(InstalledModuleDto::from(updated)))
}

/// A text channel `caller` could post in themselves: the module is let in on their word, so a
/// channel they cannot see answers like one that is not there, and one they cannot post in is refused.
async fn text_channel(state: &AppState, caller: UserId, raw: &str) -> Result<ChannelId, ApiError> {
    let missing = ApiError::BadRequest("channel_id is not a text channel");
    let Ok(id) = Uuid::parse_str(raw).map(ChannelId) else {
        return Err(missing);
    };
    let held = state.store.permissions_in_channel(caller, id).await?;
    if !held.contains(Permissions::VIEW_CHANNEL) {
        return Err(missing);
    }
    match state.store.channel(id).await? {
        Some(channel) if channel.kind == "text" && !channel.is_thread() => {}
        _ => return Err(missing),
    }
    match held.contains(Permissions::SEND_MESSAGES) {
        true => Ok(id),
        false => Err(ApiError::Forbidden),
    }
}

/// How often due module schedules are checked; the shortest interval a
/// manifest may declare is five minutes, so this is precise enough.
const MODULE_SCHEDULE_INTERVAL: std::time::Duration = std::time::Duration::from_secs(60);

/// Runs modules' scheduled commands; see [`run_due`].
pub(crate) fn spawn_sweep(state: AppState) {
    let first = std::future::ready(crate::sleep::unless_woken(MODULE_SCHEDULE_INTERVAL));
    crate::sweeps::spawn_sweep_after(first, MODULE_SCHEDULE_INTERVAL, move || {
        let state = state.clone();
        async move {
            match run_due(&state, crate::store::now_ms()).await {
                Ok(0) => {}
                Ok(count) => tracing::debug!(count, "ran scheduled module commands"),
                Err(err) => tracing::warn!(error = %err, "module schedule sweep failed"),
            }
        }
    });
}

/// Whether a module's principal may still act on its own: not deleted, and not removed from the Space.
pub(crate) async fn principal_may_act(state: &AppState, principal: UserId) -> anyhow::Result<bool> {
    if state.store.user_profile(principal).await?.is_none() {
        return Ok(false);
    }
    Ok(!state.store.is_removed(principal).await?)
}

/// Whether `schedule` is due at `now`, given when it last ran.
pub(crate) fn is_due(schedule: &ModuleSchedule, last_run_at: Option<i64>, now: i64) -> bool {
    last_run_at.is_none_or(|last| last > now || now - last >= every_ms(schedule))
}

/// When the next scheduled command is due, in the past when it is overdue.
pub(crate) async fn next_run(state: &AppState) -> anyhow::Result<Option<i64>> {
    let mut next = None;
    for module in state.store.list_installed_modules().await? {
        if place(state, &module).await?.is_none() {
            continue;
        }
        let last_runs = state.store.module_schedule_runs(&module.id).await?;
        for schedule in &module.schedules {
            let last = last_runs.get(&schedule.command).copied();
            let at = last.map_or(0, |last| last + every_ms(schedule));
            next = Some(next.map_or(at, |next: i64| next.min(at)));
        }
    }
    Ok(next)
}

fn every_ms(schedule: &ModuleSchedule) -> i64 {
    i64::from(schedule.every_minutes) * 60_000
}

/// Runs every due scheduled command once, one at a time so a busy tick
/// cannot pile module runs onto the blocking pool; returns how many ran.
pub async fn run_due(state: &AppState, now: i64) -> anyhow::Result<usize> {
    let mut ran = 0;
    for module in state.store.list_installed_modules().await? {
        match run_module_due(state, &module, now).await {
            Ok(count) => ran += count,
            Err(err) => {
                tracing::warn!(module = %module.id, error = %err, "module schedule check failed")
            }
        }
    }
    Ok(ran)
}

/// As whom and where `module` runs its schedules; `None` while it may not.
async fn place(
    state: &AppState,
    module: &InstalledModule,
) -> anyhow::Result<Option<(UserId, ChannelId)>> {
    let (Some(bot), Some(channel)) = (module.bot_user_id, module.schedule_channel_id) else {
        return Ok(None);
    };
    if !module.enabled || !schedule_approved(module) {
        return Ok(None);
    }
    // A deleted or removed principal keeps its overwrite, so this is what stops it.
    Ok(principal_may_act(state, bot)
        .await?
        .then_some((bot, channel)))
}

async fn run_module_due(
    state: &AppState,
    module: &InstalledModule,
    now: i64,
) -> anyhow::Result<usize> {
    let Some((bot, channel)) = place(state, module).await? else {
        return Ok(0);
    };
    let last_runs = state.store.module_schedule_runs(&module.id).await?;
    let mut ran = 0;
    for schedule in &module.schedules {
        if !is_due(schedule, last_runs.get(&schedule.command).copied(), now) {
            continue;
        }
        // Recorded first, so a run that crashes the tick is not retried every minute.
        state
            .store
            .record_module_schedule_run(&module.id, &schedule.command, now)
            .await?;
        run_one(state, module, bot, channel, &schedule.command).await;
        ran += 1;
    }
    Ok(ran)
}

async fn run_one(
    state: &AppState,
    module: &InstalledModule,
    bot: UserId,
    channel: ChannelId,
    command: &str,
) {
    let surface = scheduled_surface(state, module, bot, channel);
    let request = RunRequest {
        caller: bot,
        command,
        input: "",
        kind: RunKind::Background,
        context: RunContext {
            channel: Some(channel),
            voice_channel: None,
        },
        member: None,
    };
    match run_installed(state, module, &request, surface).await {
        Ok(outcome) if outcome.ok => {}
        Ok(outcome) => {
            tracing::info!(module = %module.id, command, error = %outcome.payload, "scheduled module run failed");
        }
        Err(err) => {
            let status = axum::response::IntoResponse::into_response(err).status();
            tracing::warn!(module = %module.id, command, %status, "scheduled module run refused");
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn every(minutes: u32) -> ModuleSchedule {
        ModuleSchedule {
            command: "poll".into(),
            every_minutes: minutes,
        }
    }

    #[test]
    fn a_schedule_never_run_is_due_and_then_waits_its_interval() {
        assert!(is_due(&every(15), None, 0));
        assert!(!is_due(&every(15), Some(0), 15 * 60_000 - 1));
        assert!(is_due(&every(15), Some(0), 15 * 60_000));
    }

    #[test]
    fn a_run_stamped_in_the_future_is_due_when_the_clock_moved_back() {
        assert!(is_due(&every(15), Some(1_000_000), 10));
    }
}
