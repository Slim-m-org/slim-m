// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Host-run connectors (decision 0134): the server asks the separate supervisor to create,
//! start, stop and remove a connector's container. Built only when the operator sets
//! `SLIMM_CONNECTOR_SUPERVISOR_SOCKET` and `SLIMM_SUPERVISOR_SECRET`; unset, nothing here runs.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, RwLock};

use serde_json::Value;
use tokio::sync::Notify;

use super::error::ApiError;

pub mod client;
pub(crate) mod crashes;
pub(crate) mod lifecycle;
mod monitor;

pub use client::{SupervisorClient, SupervisorError};
pub use monitor::{spawn_monitor, tick};

/// The supervisor's last known answer.
#[derive(Debug, Clone, PartialEq)]
pub enum Health {
    /// Not asked yet.
    Unknown,
    /// `hello` answered; the body says whether the runtime can enforce the sandbox.
    Up(Value),
    /// The supervisor or its runtime could not be reached.
    Down(String),
}

/// The client, what the server last heard from it, and each connector's crash log.
pub struct HostRunner {
    pub(crate) client: SupervisorClient,
    /// The address a connector reaches the server's API at, handed over as `SLIMM_API_URL`.
    pub(crate) api_url: String,
    health: RwLock<Health>,
    pub(crate) crashes: Mutex<HashMap<String, crashes::CrashLog>>,
    pub(crate) retries: Mutex<HashMap<String, crashes::Retry>>,
    /// Connectors the supervisor last reported as not running, by module id.
    down: Mutex<HashSet<String>>,
    pub(crate) wake: Notify,
    clock: Box<dyn Fn() -> i64 + Send + Sync>,
    /// Installs, starts and removals asked for and not done, by module id.
    actions: Mutex<HashMap<String, usize>>,
    /// Held by a monitor pass, and by an uninstall that must not meet one halfway.
    pass_gate: tokio::sync::Mutex<()>,
}

pub type HostRun = Arc<HostRunner>;

/// One under way and two waiting for it; each can take minutes and holds a request's place.
const ACTIONS_PER_MODULE: usize = 3;

/// What an admin asked of one connector's container, counted until dropped.
pub(crate) struct ContainerAction {
    runner: HostRun,
    module_id: String,
}

impl ContainerAction {
    /// For before anything is stored, so a refusal changes nothing. Turning a connector off
    /// needs none: that must always be possible.
    pub(crate) fn begin(runner: &HostRun, module_id: &str) -> Result<Self, ApiError> {
        let mut actions = runner.actions();
        let count = actions.entry(module_id.to_owned()).or_default();
        if *count >= ACTIONS_PER_MODULE {
            return Err(ApiError::Conflict(
                "this connector is still busy with earlier changes; try again in a few minutes",
            ));
        }
        *count += 1;
        Ok(Self {
            runner: Arc::clone(runner),
            module_id: module_id.to_owned(),
        })
    }
}

impl Drop for ContainerAction {
    fn drop(&mut self) {
        let mut actions = self.runner.actions();
        if let Some(count) = actions.get_mut(&self.module_id) {
            *count -= 1;
            if *count == 0 {
                actions.remove(&self.module_id);
            }
        }
    }
}

impl HostRunner {
    pub fn new(client: SupervisorClient, api_url: String) -> HostRun {
        Arc::new(Self::build(client, api_url))
    }

    /// [`Self::new`] reading the time, in milliseconds, from `clock`, so a test can move it.
    #[doc(hidden)]
    pub fn with_clock(
        client: SupervisorClient,
        api_url: String,
        clock: impl Fn() -> i64 + Send + Sync + 'static,
    ) -> HostRun {
        let mut runner = Self::build(client, api_url);
        runner.clock = Box::new(clock);
        Arc::new(runner)
    }

    fn build(client: SupervisorClient, api_url: String) -> Self {
        Self {
            client,
            api_url,
            health: RwLock::new(Health::Unknown),
            crashes: Mutex::default(),
            retries: Mutex::default(),
            down: Mutex::default(),
            wake: Notify::new(),
            actions: Mutex::default(),
            pass_gate: tokio::sync::Mutex::new(()),
            clock: Box::new(crate::store::now_ms),
        }
    }

    /// The time the monitor measures backoffs and crash windows by.
    pub(crate) fn now(&self) -> i64 {
        (self.clock)()
    }

    /// `None` unless both the socket and a secret are configured.
    pub fn from_config(config: &crate::config::Config) -> Option<HostRun> {
        let socket = config.connector_supervisor_socket.as_deref()?;
        let Some(secret) = config.supervisor_secret.clone() else {
            tracing::warn!(
                "SLIMM_CONNECTOR_SUPERVISOR_SOCKET is set without SLIMM_SUPERVISOR_SECRET; host-run connectors stay off"
            );
            return None;
        };
        let api_url = config
            .connector_api_url
            .clone()
            .unwrap_or_else(|| "http://server:8080".to_owned());
        Some(Self::new(SupervisorClient::new(socket, secret), api_url))
    }

    pub fn health(&self) -> Health {
        self.health
            .read()
            .map(|h| h.clone())
            .unwrap_or(Health::Unknown)
    }

    pub(crate) fn set_health(&self, health: Health) {
        if let Ok(mut current) = self.health.write() {
            *current = health;
        }
    }

    /// Why the runtime cannot take a request right now, or `None` when it can.
    pub fn unavailable_reason(&self) -> Option<String> {
        match self.health() {
            Health::Up(hello) if hello.get("ready").and_then(Value::as_bool) != Some(false) => None,
            Health::Up(hello) => Some(problems(&hello)),
            Health::Down(reason) => Some(reason),
            Health::Unknown => Some("the connector supervisor has not answered yet".to_owned()),
        }
    }

    /// Waits for a running monitor pass to finish and keeps the next from starting until dropped.
    pub async fn pause_monitor(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.pass_gate.lock().await
    }

    fn actions(&self) -> MutexGuard<'_, HashMap<String, usize>> {
        self.actions.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Asks the monitor to reconcile now instead of at its next tick.
    pub fn nudge(&self) {
        self.wake.notify_one();
    }

    pub(crate) fn restarts(&self, module_id: &str) -> usize {
        self.crashes
            .lock()
            .map(|c| c.get(module_id).map_or(0, crashes::CrashLog::restarts))
            .unwrap_or(0)
    }

    pub(crate) fn forget_crashes(&self, module_id: &str) {
        if let Ok(mut crashes) = self.crashes.lock() {
            crashes.remove(module_id);
        }
        if let Ok(mut retries) = self.retries.lock() {
            retries.remove(module_id);
        }
    }

    pub(crate) fn set_running(&self, module_id: &str, running: bool) {
        if let Ok(mut down) = self.down.lock() {
            if running {
                down.remove(module_id);
            } else {
                down.insert(module_id.to_owned());
            }
        }
    }

    fn known_down(&self, module_id: &str) -> bool {
        self.down.lock().is_ok_and(|d| d.contains(module_id))
    }

    /// Whether a failed create or start for this connector may be tried again now.
    pub(crate) fn retry_due(&self, module_id: &str, now: i64) -> bool {
        self.retries
            .lock()
            .map(|r| r.get(module_id).is_none_or(|r| r.due(now)))
            .unwrap_or(true)
    }

    pub(crate) fn note_attempt(&self, module_id: &str, ok: bool, now: i64) {
        if let Ok(mut retries) = self.retries.lock() {
            if ok {
                retries.remove(module_id);
            } else {
                retries.entry(module_id.to_owned()).or_default().failed(now);
            }
        }
    }
}

fn problems(hello: &Value) -> String {
    let listed: Vec<&str> = hello
        .get("problems")
        .and_then(Value::as_array)
        .map(|p| p.iter().filter_map(Value::as_str).collect())
        .unwrap_or_default();
    format!(
        "the container runtime cannot enforce the sandbox: {}",
        listed.join("; ")
    )
}

/// Whether a host-run connector is known not to be running (stopped, crashed, refused or turned
/// off), so a member's run reads as offline at once even while a dying socket lingers.
pub(crate) async fn known_offline(state: &crate::http::AppState, module_id: &str) -> bool {
    let Ok(Some(record)) = state.store.host_run(module_id).await else {
        return false;
    };
    if !record.enabled || record.refused || record.crash_disabled_at.is_some() {
        return true;
    }
    state
        .dock
        .host_run()
        .is_some_and(|runner| runner.known_down(module_id))
}
