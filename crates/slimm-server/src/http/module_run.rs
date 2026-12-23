// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Running an installed module once it is gated: the wire request it reads,
//! the response it returns, and the artifact check before it runs. Shared by
//! commands people invoke (`super::module_commands`) and scheduled runs
//! (`super::module_schedule`).

use std::collections::BTreeMap;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Instant;

use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};

use super::AppState;
use super::error::ApiError;
use super::module_commands::CommandOutcome;
use super::module_host::effective_capabilities;
use crate::ids::{ChannelId, UserId};
use crate::module_runtime::{CapabilitySurface, ModuleHost, RunError, RunLane, RunLimits};
use crate::store::{InstalledModule, RunResult, RunTiming, now_ms};

#[derive(Serialize)]
struct ModuleWireRequest<'a> {
    command: &'a str,
    input: &'a str,
    caller: ModuleCaller,
    entropy: String,
    /// The host's wall clock, UTC epoch milliseconds: a module has no clock of its own.
    now_ms: i64,
    /// The admin's values over the manifest's defaults, left out when empty; secrets are never here.
    #[serde(skip_serializing_if = "BTreeMap::is_empty")]
    settings: BTreeMap<String, serde_json::Value>,
    /// Where the run came from, left out when it came from nowhere in particular.
    #[serde(skip_serializing_if = "ModuleContext::is_empty")]
    context: ModuleContext,
}

/// Where a run was started, so a module can keep state per channel.
/// Ids only: nothing about the channel's contents or members.
#[derive(Clone, Copy, Default)]
pub(crate) struct RunContext {
    /// The channel a command was typed in or a surface lives in.
    pub(crate) channel: Option<ChannelId>,
    /// The voice channel the invoker is in, only when the host confirmed it.
    pub(crate) voice_channel: Option<ChannelId>,
}

#[derive(Serialize)]
struct ModuleContext {
    #[serde(skip_serializing_if = "Option::is_none")]
    channel_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    voice_channel_id: Option<String>,
}

impl ModuleContext {
    fn is_empty(&self) -> bool {
        self.channel_id.is_none() && self.voice_channel_id.is_none()
    }
}

impl From<RunContext> for ModuleContext {
    fn from(context: RunContext) -> Self {
        Self {
            channel_id: context.channel.map(|id| id.to_string()),
            voice_channel_id: context.voice_channel.map(|id| id.to_string()),
        }
    }
}

/// 16 fresh random bytes as hex, new for every run. A module has no random
/// source, so this is the only thing a roll can vary with. See
/// docs/decisions/0038-module-caller-id.md, "Amended 2026-10-06".
fn run_entropy() -> String {
    let mut bytes = [0u8; 16];
    OsRng.fill_bytes(&mut bytes);
    crate::media::to_hex(&bytes)
}

/// Who is asking: an id a module can dedupe against, and the name other members see for them.
/// See docs/decisions/0038-module-caller-id.md.
#[derive(Serialize)]
struct ModuleCaller {
    id: String,
    /// A snapshot at run time; left out when the account cannot be read.
    #[serde(skip_serializing_if = "Option::is_none")]
    name: Option<String>,
}

#[derive(Deserialize)]
struct ModuleWireResponse {
    ok: bool,
    #[serde(default)]
    output: Option<String>,
    #[serde(default)]
    error: Option<String>,
}

/// Who started a run, which decides its lane and how it is held to account.
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum RunKind {
    /// A member invoked a command and waits for the answer.
    Command,
    /// The host started it (schedule or pushed event): it draws on the
    /// background lane, `ok:false` counts as failed, and the circuit breaker watches it.
    Background,
    /// A slot fill: its own lane, `ok:false` counts as failed in the stats,
    /// but a member viewing profiles can never trip the breaker.
    Slot,
    /// A hook on a member's action; it draws on its own lane, is held to a short budget,
    /// and counts toward the circuit breaker like a background run.
    Hook,
    /// A participant's input to a shared room (decision 0131): the member's own lane, and a
    /// failure or a reply outside `room/1` counts toward the circuit breaker.
    Room,
}

/// One gated run: who asked, for which command, and what started it.
pub(crate) struct RunRequest<'a> {
    pub(crate) caller: UserId,
    pub(crate) command: &'a str,
    pub(crate) input: &'a str,
    pub(crate) kind: RunKind,
    pub(crate) context: RunContext,
    /// Set for a hook run: where its stats are kept and whether a refusal stands in for a failure.
    pub(crate) hook: Option<HookRun<'a>>,
}

/// What the host knows about the hook a run belongs to.
#[derive(Clone, Copy)]
pub(crate) struct HookRun<'a> {
    pub(crate) stats_key: &'a str,
    pub(crate) fail_closed: bool,
    /// Where the fuel it burned is added, for the budget of the whole message.
    pub(crate) spent: &'a AtomicU64,
}

/// Runs an already-gated command on `module`, with `surface` as its
/// capabilities, and records how it went. Shared by invoked runs and
/// scheduled ones.
pub(crate) async fn run_installed(
    state: &AppState,
    module: &InstalledModule,
    request: &RunRequest<'_>,
    surface: CapabilitySurface,
) -> Result<CommandOutcome, ApiError> {
    super::module_compat::require_compatible(module)?;
    let started = Instant::now();
    let (ran, fuel_used) = run_checked(state, module, request, surface).await;
    if let (Some(hook), Some(fuel)) = (request.hook, fuel_used) {
        hook.spent.fetch_add(fuel, Ordering::Relaxed);
    }
    let ran = if request.kind == RunKind::Room {
        ran.map(super::module_rooms::held_to_contract)
    } else {
        ran
    };
    if request.kind == RunKind::Slot
        && ran
            .as_ref()
            .is_ok_and(super::module_breaker::was_turned_away)
    {
        return ran;
    }
    let result = match &ran {
        Ok(outcome) if outcome.host_failed || (!outcome.ok && request.kind != RunKind::Command) => {
            RunResult::Failed(failure_text(request.kind, outcome))
        }
        Ok(_) => RunResult::Ok,
        Err(_) => {
            RunResult::Failed("the module could not be started; reinstall it from the Dock".into())
        }
    };
    let duration_ms = i64::try_from(started.elapsed().as_millis()).unwrap_or(i64::MAX);
    if let Err(err) = state
        .store
        .record_module_run(
            &module.id,
            request.hook.map_or(request.command, |h| h.stats_key),
            &result,
            RunTiming {
                at: now_ms(),
                duration_ms,
                fuel_used: fuel_used.and_then(|fuel| i64::try_from(fuel).ok()),
            },
        )
        .await
    {
        tracing::warn!(%err, module = %module.id, "could not record a module run");
    }
    if matches!(
        request.kind,
        RunKind::Background | RunKind::Hook | RunKind::Room
    ) {
        let keep_on = request.hook.is_some_and(|h| h.fail_closed);
        let outcome = ran.as_ref().ok();
        super::module_breaker::note_background_run(
            state,
            module,
            (request.kind, &result),
            (outcome, keep_on),
        )
        .await;
    }
    ran
}

/// What is stored for a failed run; a hook sees every member's text, so it never keeps the module's own words.
fn failure_text(kind: RunKind, outcome: &CommandOutcome) -> String {
    if kind == RunKind::Hook {
        return super::module_hooks::failure_category(outcome).to_owned();
    }
    outcome.payload.clone()
}

/// The run and the fuel it burned, when that could be read.
async fn run_checked(
    state: &AppState,
    module: &InstalledModule,
    request: &RunRequest<'_>,
    surface: CapabilitySurface,
) -> (Result<CommandOutcome, ApiError>, Option<u64>) {
    match prepare_and_run(state, module, request, surface).await {
        Ok((outcome, fuel)) => (Ok(outcome), fuel),
        Err(err) => (Err(err), None),
    }
}

async fn prepare_and_run(
    state: &AppState,
    module: &InstalledModule,
    request: &RunRequest<'_>,
    surface: CapabilitySurface,
) -> Result<(CommandOutcome, Option<u64>), ApiError> {
    if module.is_connector() {
        let outcome = super::connector_runs::run(state, module, request).await?;
        return Ok((outcome, None));
    }
    let module_id = module.id.as_str();
    let Some(stored_sha256) = state.store.module_artifact_sha256(module_id).await? else {
        return Err(ApiError::Conflict(
            "module has no stored artifact; reinstall it from the Dock",
        ));
    };
    if stored_sha256 != module.artifact_sha256 {
        return Err(ApiError::Conflict(
            "module's stored artifact does not match its approved version; reinstall it from the Dock",
        ));
    }
    let mut limits = RunLimits::from(&module.runtime_limits);
    if request.kind == RunKind::Hook {
        limits.wall = super::module_hooks::HOOK_WALL;
        limits.fuel = limits.fuel.min(super::module_hooks::HOOK_FUEL);
    } else if effective_capabilities(module)
        .iter()
        .any(|c| c == "net.fetch")
    {
        limits = limits.for_fetching();
    }
    let request_json = wire_request(state, module, request, request.context)
        .await?
        .into_bytes();

    let store = state.store.clone();
    let (ran, fuel) = ModuleHost::run_metered_in(
        lane_for(request),
        &module.artifact_sha256,
        (limits, request_json, surface),
        || async move {
            match store.module_artifact(module_id).await {
                Ok(Some((_, wasm))) => Ok(wasm),
                _ => Err(RunError::Instantiate(
                    "module artifact is unavailable".into(),
                )),
            }
        },
    )
    .await;
    let outcome = match ran {
        Ok(bytes) => {
            super::module_timers::apply(state, module, request, &bytes).await;
            interpret(&bytes)
        }
        Err(err) => CommandOutcome::host_failure(describe(&err)),
    };
    Ok((outcome, fuel))
}

/// The run request a module reads, as JSON: the same for a WASM module and a connector.
pub(super) async fn wire_request(
    state: &AppState,
    module: &InstalledModule,
    request: &RunRequest<'_>,
    context: RunContext,
) -> Result<String, ApiError> {
    let module_id = module.id.as_str();
    let settings = state
        .store
        .module_run_settings(module_id, &module.settings_schema)
        .await?;
    let caller_key = state.store.module_caller_key().await?;
    let name = match request.kind {
        RunKind::Room => None,
        _ => super::module_caller::caller_name(&state.store, request.caller).await,
    };
    serde_json::to_string(&ModuleWireRequest {
        command: request.command,
        input: request.input,
        caller: ModuleCaller {
            id: super::module_caller::module_caller_id(&caller_key, module_id, request.caller),
            name,
        },
        entropy: run_entropy(),
        now_ms: now_ms(),
        settings,
        context: context.into(),
    })
    .map_err(|_| ApiError::Internal)
}

/// The pool of run slots a request draws from; a member's own commands are capped per member.
fn lane_for(request: &RunRequest<'_>) -> RunLane {
    match request.kind {
        RunKind::Command | RunKind::Room => RunLane::MemberOf(request.caller),
        RunKind::Background => RunLane::Background,
        RunKind::Slot => RunLane::Slot,
        RunKind::Hook => RunLane::Hook,
    }
}

/// The module's own answer, or a host failure when it is not the ABI's shape.
pub(super) fn interpret(bytes: &[u8]) -> CommandOutcome {
    match serde_json::from_slice::<ModuleWireResponse>(bytes) {
        Ok(wire) if wire.ok && wire.output.is_some() => CommandOutcome {
            ok: true,
            payload: wire.output.unwrap_or_default(),
            host_failed: false,
        },
        Ok(wire) if !wire.ok && wire.error.is_some() => CommandOutcome {
            ok: false,
            payload: wire.error.unwrap_or_default(),
            host_failed: false,
        },
        _ => CommandOutcome::host_failure("module returned a malformed response".to_string()),
    }
}

/// A message safe to hand back to the caller: every [`RunError`] variant is
/// already a clean, non-sensitive description (see its own `Display`), never
/// a stack trace or an internal type path.
fn describe(err: &RunError) -> String {
    err.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lane(kind: RunKind, caller: UserId) -> RunLane {
        lane_for(&RunRequest {
            caller,
            command: "run",
            input: "",
            kind,
            hook: None,
            context: RunContext::default(),
        })
    }

    #[test]
    fn a_members_command_is_capped_to_that_member_and_other_runs_are_not() {
        let member = UserId::generate();
        assert_eq!(lane(RunKind::Command, member), RunLane::MemberOf(member));
        assert_eq!(lane(RunKind::Background, member), RunLane::Background);
        assert_eq!(lane(RunKind::Slot, member), RunLane::Slot);
        assert_eq!(lane(RunKind::Hook, member), RunLane::Hook);
        assert_eq!(lane(RunKind::Room, member), RunLane::MemberOf(member));
    }
}
