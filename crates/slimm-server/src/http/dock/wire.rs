// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Wire DTOs for the Dock's HTTP surface, kept apart from `dock.rs`'s
//! handlers and `manifest.rs`'s parsing purely to hold the file budget - see
//! `http::link_preview`'s own split for the precedent.

use serde::Serialize;

use super::manifest::{IndexEntry, Manifest, ManifestExtensionPoint};
use crate::module_runtime::{MAX_ENTRIES, MAX_TOTAL_BYTES, RunLimits};
use crate::store::{
    HookDecl, HookKind, InstalledModule, ModuleExtensionPoint, ModuleExtensionPointSpec,
    ModuleHealth, ModuleRunStat, StorageUsage,
};

#[derive(Serialize)]
pub(super) struct IndexEntryDto {
    id: String,
    name: String,
    version: String,
    summary: String,
    /// True when another source already owns this id, so it cannot be
    /// installed from the source being listed (decision 0046).
    shadowed: bool,
    /// Versions the registry withdrew; empty when none.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    withdrawn: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    withdrawn_reason: Option<String>,
}

impl IndexEntryDto {
    pub(super) fn new(entry: IndexEntry, shadowed: bool) -> Self {
        Self {
            id: entry.id,
            name: entry.name,
            version: entry.version,
            summary: entry.summary,
            shadowed,
            withdrawn: entry.withdrawn,
            withdrawn_reason: entry.withdrawn_reason,
        }
    }
}

#[derive(Serialize)]
pub(super) struct ArtifactDto {
    kind: String,
    path: String,
    sha256: String,
}

#[derive(Serialize)]
pub(super) struct LimitsDto {
    memory_mb: Option<u64>,
    wall_ms: Option<u64>,
    fuel: Option<u64>,
}

#[derive(Serialize)]
pub(super) struct RuntimeDto {
    backend: String,
    limits: LimitsDto,
}

#[derive(Serialize)]
pub(super) struct PermissionDto {
    key: String,
    name: String,
    description: String,
}

#[derive(Serialize)]
pub(super) struct ExtensionPointDto {
    kind: String,
    name: String,
    description: Option<String>,
    permission: Option<String>,
    /// Omitted rather than `null` when absent: the response contract's JSON Schema has no `nullable`.
    #[serde(skip_serializing_if = "Option::is_none")]
    command: Option<String>,
    /// For a `code-block-runner` only: the fenced-block language it
    /// matches, or absent for a wildcard that matches any block. Omitted
    /// rather than sent as `null`, for the same reason as `command` above.
    #[serde(skip_serializing_if = "Option::is_none")]
    language: Option<String>,
}

/// A module's full manifest, as the Dock shows an admin before install: every
/// permission it will add and every capability it asks for.
#[derive(Serialize)]
pub(super) struct ManifestDto {
    id: String,
    name: String,
    version: String,
    summary: String,
    author: Option<String>,
    artifact: ArtifactDto,
    runtime: RuntimeDto,
    permissions: Vec<PermissionDto>,
    capabilities: Vec<String>,
    extension_points: Vec<ExtensionPointDto>,
    /// Where `net.fetch` may reach; absent when the module declares none.
    #[serde(skip_serializing_if = "Option::is_none")]
    network: Option<NetworkDto>,
    /// Commands the host runs on a timer once `schedule` is approved.
    schedules: Vec<ScheduleDto>,
    /// What each version changed, newest first; empty when none is published.
    changelog: Vec<ChangelogEntryDto>,
    /// The module's own words about what it does with a call it hears; shown at consent.
    #[serde(skip_serializing_if = "Option::is_none")]
    call_audio: Option<CallAudioDto>,
    /// The page the module opens inside the app (decision 0149); shown at consent.
    #[serde(skip_serializing_if = "Option::is_none")]
    web_app: Option<WebAppDto>,
    /// Sent back with the install so consent is bound to what was reviewed.
    review_digest: String,
    #[serde(flatten)]
    platform: PlatformDto,
    #[serde(flatten)]
    connector: super::dock_connector::ConnectorAskDto,
}

#[derive(Serialize)]
struct WebAppDto {
    title: String,
    max_players: u32,
    /// Set when the page keeps data every member who can open it can read.
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    shared_data: bool,
    sha256: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    permission: Option<String>,
}

#[derive(Serialize)]
struct CallAudioDto {
    purpose: String,
    keeps: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    permission: Option<String>,
}

/// The module-platform sections of decision 0091, each left out when unused so
/// a module that declares none answers exactly as before.
#[derive(Serialize)]
pub(in crate::http) struct PlatformDto {
    #[serde(skip_serializing_if = "is_zero")]
    addon_api: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    addon_api_max: Option<u32>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    subscriptions: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    settings: Vec<crate::store::ModuleSettingDef>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    slots: Vec<crate::store::ModuleSlot>,
    #[serde(skip_serializing_if = "serde_json::Value::is_null")]
    data: serde_json::Value,
    /// Where it asks to stand in front of a message; shown at consent.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    interceptors: Vec<HookDto>,
    /// The permission checks it asks to be able to deny; shown at consent.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    permission_hooks: Vec<HookDto>,
}

/// One hook a manifest declares and what it reads there.
#[derive(Serialize)]
pub(in crate::http) struct HookDto {
    /// The hook point for an interceptor, the action for a permission hook.
    hook: String,
    #[serde(skip_serializing_if = "String::is_empty")]
    phase: String,
    reads: Vec<String>,
}

fn hook_dtos(hooks: &[HookDecl], kind: HookKind) -> Vec<HookDto> {
    hooks
        .iter()
        .filter(|h| h.kind == kind)
        .map(|h| HookDto {
            hook: h.hook.clone(),
            phase: h.phase.clone(),
            reads: h.reads.clone(),
        })
        .collect()
}

fn is_zero(n: &u32) -> bool {
    *n == 0
}

#[derive(Serialize)]
pub(super) struct ChangelogEntryDto {
    version: String,
    changes: Vec<String>,
}

#[derive(Serialize)]
pub(in crate::http) struct ScheduleDto {
    command: String,
    every_minutes: u32,
}

#[derive(Serialize)]
pub(super) struct NetworkDto {
    hosts: Vec<String>,
    /// Whether the module asks to reach local network addresses.
    local: bool,
}

impl From<Manifest> for ManifestDto {
    fn from(m: Manifest) -> Self {
        Self {
            connector: super::dock_connector::ConnectorAskDto::of(&m),
            review_digest: m.review_digest(),
            id: m.id,
            name: m.name,
            version: m.version,
            summary: m.summary,
            author: m.author,
            artifact: ArtifactDto {
                kind: m.artifact.kind,
                path: m.artifact.path,
                sha256: m.artifact.sha256,
            },
            runtime: RuntimeDto {
                backend: m.runtime.backend,
                limits: LimitsDto {
                    memory_mb: m.runtime.limits.memory_mb,
                    wall_ms: m.runtime.limits.wall_ms,
                    fuel: m.runtime.limits.fuel,
                },
            },
            permissions: m
                .permissions
                .into_iter()
                .map(|p| PermissionDto {
                    key: p.key,
                    name: p.name,
                    description: p.description,
                })
                .collect(),
            capabilities: m.capabilities,
            extension_points: m.extension_points.into_iter().map(Into::into).collect(),
            network: (!m.network.hosts.is_empty()).then_some(NetworkDto {
                hosts: m.network.hosts,
                local: m.network.local,
            }),
            schedules: m
                .schedules
                .into_iter()
                .map(|s| ScheduleDto {
                    command: s.command,
                    every_minutes: s.every_minutes,
                })
                .collect(),
            changelog: m
                .changelog
                .into_iter()
                .map(|e| ChangelogEntryDto {
                    version: e.version,
                    changes: e.changes,
                })
                .collect(),
            call_audio: m.call_audio.map(|c| CallAudioDto {
                purpose: c.purpose,
                keeps: c.keeps,
                permission: c.permission,
            }),
            web_app: m.web_app.map(|w| WebAppDto {
                title: w.title,
                max_players: w.max_players,
                shared_data: w.shared_data,
                sha256: w.sha256,
                permission: w.permission,
            }),
            platform: PlatformDto {
                addon_api: m.platform.addon_api,
                addon_api_max: m.platform.addon_api_max,
                subscriptions: m.platform.subscriptions,
                settings: m.platform.settings_schema,
                slots: m.platform.slots,
                data: m.platform.data_schema,
                interceptors: hook_dtos(&m.platform.hooks, HookKind::Interceptor),
                permission_hooks: hook_dtos(&m.platform.hooks, HookKind::Permission),
            },
        }
    }
}

/// One installed module, as `GET /space/dock/installed` and every lifecycle
/// verb answer with. `extension_points` is surfaced here (rather than only
/// in the pre-install `ManifestDto`) so a client can discover which commands
/// an already-installed module offers, and which permission each needs,
/// without re-browsing the Dock.
#[derive(Serialize)]
pub(in crate::http) struct InstalledModuleDto {
    id: String,
    name: String,
    version: String,
    artifact_sha256: String,
    approved_capabilities: Vec<String>,
    /// The host capabilities an admin approved the module to use at install;
    /// empty for a module installed before that approval existed.
    approved_host_capabilities: Vec<String>,
    extension_points: Vec<ExtensionPointDto>,
    enabled: bool,
    installed_at: i64,
    /// The community source's `owner/repo`; absent for the official source.
    #[serde(skip_serializing_if = "Option::is_none")]
    source_repo: Option<String>,
    /// The hosts approved with `net.fetch`; empty without it.
    network_hosts: Vec<String>,
    /// Whether the admin gave the second approval for local addresses.
    local_network_approved: bool,
    schedules: Vec<ScheduleDto>,
    /// The module's own principal, which its scheduled runs post as.
    #[serde(skip_serializing_if = "Option::is_none")]
    bot_user_id: Option<String>,
    /// Where its scheduled runs post; absent until an admin chooses.
    #[serde(skip_serializing_if = "Option::is_none")]
    schedule_channel_id: Option<String>,
    /// How each of its commands has run lately; only the installed listing carries it.
    #[serde(skip_serializing_if = "Option::is_none")]
    run_stats: Option<Vec<RunStatDto>>,
    /// What its `kv.store` holds against the limits; only the installed listing carries it.
    #[serde(skip_serializing_if = "Option::is_none")]
    storage: Option<StorageDto>,
    /// Failed events or scheduled runs in a row; five turn the module off.
    consecutive_failures: i64,
    /// Why the host turned the module off, until an admin enables it again.
    #[serde(skip_serializing_if = "Option::is_none")]
    disabled_reason: Option<String>,
    /// Pushed events its queue dropped because it fell behind.
    events_dropped: i64,
    /// Pushed events waiting for it right now; only the installed listing carries it.
    #[serde(skip_serializing_if = "Option::is_none")]
    queue_depth: Option<i64>,
    /// The fuel one run may burn, the ceiling the run stats' fuel is read against.
    fuel_limit: i64,
    /// Why the registry withdrew the installed version; only the installed listing carries it.
    #[serde(skip_serializing_if = "Option::is_none")]
    withdrawn_reason: Option<String>,
    #[serde(flatten)]
    platform: PlatformDto,
    #[serde(flatten)]
    pub(super) connector: super::dock_connector::ConnectorInstalledDto,
}

#[derive(Serialize)]
pub(in crate::http) struct RunStatDto {
    command: String,
    run_count: i64,
    failure_count: i64,
    last_run_at: i64,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_ok_at: Option<i64>,
    /// When the current run of failures began; absent while the last run succeeded.
    #[serde(skip_serializing_if = "Option::is_none")]
    failing_since: Option<i64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_error: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    last_error_at: Option<i64>,
    last_duration_ms: i64,
    max_duration_ms: i64,
    /// Fuel the last run burned; absent when it could not be read. The limit is on the module.
    #[serde(skip_serializing_if = "Option::is_none")]
    last_fuel_used: Option<i64>,
    max_fuel_used: i64,
}

impl From<ModuleRunStat> for RunStatDto {
    fn from(s: ModuleRunStat) -> Self {
        Self {
            command: s.command,
            run_count: s.run_count,
            failure_count: s.failure_count,
            last_run_at: s.last_run_at,
            last_ok_at: s.last_ok_at,
            failing_since: s.failing_since,
            last_error: s.last_error,
            last_error_at: s.last_error_at,
            last_duration_ms: s.last_duration_ms,
            max_duration_ms: s.max_duration_ms,
            last_fuel_used: s.last_fuel_used,
            max_fuel_used: s.max_fuel_used,
        }
    }
}

#[derive(Serialize)]
pub(in crate::http) struct StorageDto {
    entries: i64,
    bytes: i64,
    max_entries: i64,
    max_bytes: i64,
    /// What the module's web app keeps for members, outside the allowance above.
    member_entries: i64,
    member_bytes: i64,
}

impl From<StorageUsage> for StorageDto {
    fn from(u: StorageUsage) -> Self {
        Self {
            entries: u.entries,
            bytes: u.bytes,
            max_entries: MAX_ENTRIES as i64,
            max_bytes: MAX_TOTAL_BYTES as i64,
            member_entries: u.member_entries,
            member_bytes: u.member_bytes,
        }
    }
}

impl InstalledModuleDto {
    /// Adds the breaker's count, its stated reason and the dropped-event count.
    pub(in crate::http) fn with_health(mut self, health: ModuleHealth) -> Self {
        self.consecutive_failures = health.consecutive_failures;
        self.disabled_reason = health.disabled_reason;
        self.events_dropped = health.events_dropped;
        self
    }

    /// Adds the hooks the module was installed with, which an update is compared against.
    pub(in crate::http) fn with_hooks(mut self, hooks: &[HookDecl]) -> Self {
        self.platform.interceptors = hook_dtos(hooks, HookKind::Interceptor);
        self.platform.permission_hooks = hook_dtos(hooks, HookKind::Permission);
        self
    }

    /// Marks the installed version as withdrawn by the registry, with its reason.
    pub(in crate::http) fn with_withdrawal(mut self, reason: Option<String>) -> Self {
        self.withdrawn_reason = reason;
        self
    }

    /// Adds how many pushed events are waiting for the module.
    pub(in crate::http) fn with_queue_depth(mut self, depth: usize) -> Self {
        self.queue_depth = Some(i64::try_from(depth).unwrap_or(i64::MAX));
        self
    }

    /// Adds what the admin's installed list shows beside the module itself.
    pub(in crate::http) fn with_activity(
        mut self,
        stats: Vec<ModuleRunStat>,
        usage: StorageUsage,
    ) -> Self {
        self.run_stats = Some(stats.into_iter().map(RunStatDto::from).collect());
        self.storage = Some(usage.into());
        self
    }
}

impl From<InstalledModule> for InstalledModuleDto {
    fn from(m: InstalledModule) -> Self {
        Self {
            id: m.id,
            name: m.name,
            version: m.version,
            artifact_sha256: m.artifact_sha256,
            approved_capabilities: m.approved_capabilities,
            approved_host_capabilities: m.approved_host_capabilities,
            extension_points: m.extension_points.into_iter().map(Into::into).collect(),
            enabled: m.enabled,
            installed_at: m.installed_at,
            source_repo: m.source_repo,
            network_hosts: m.network_hosts,
            local_network_approved: m.local_network_approved,
            schedules: m
                .schedules
                .into_iter()
                .map(|s| ScheduleDto {
                    command: s.command,
                    every_minutes: s.every_minutes,
                })
                .collect(),
            bot_user_id: m.bot_user_id.map(|id| id.to_string()),
            schedule_channel_id: m.schedule_channel_id.map(|id| id.to_string()),
            run_stats: None,
            storage: None,
            consecutive_failures: 0,
            disabled_reason: None,
            events_dropped: 0,
            queue_depth: None,
            fuel_limit: i64::try_from(RunLimits::from(&m.runtime_limits).fuel).unwrap_or(i64::MAX),
            withdrawn_reason: None,
            connector: super::dock_connector::ConnectorInstalledDto::of(m.connector_permissions),
            platform: PlatformDto {
                addon_api: m.addon_api,
                addon_api_max: m.addon_api_max,
                subscriptions: m.subscriptions,
                settings: m.settings_schema,
                slots: m.slots,
                data: m.data_schema,
                interceptors: Vec::new(),
                permission_hooks: Vec::new(),
            },
        }
    }
}

impl From<ManifestExtensionPoint> for ExtensionPointDto {
    fn from(e: ManifestExtensionPoint) -> Self {
        Self {
            kind: e.kind,
            name: e.name,
            description: e.description,
            permission: e.permission,
            command: e.command,
            language: e.language,
        }
    }
}

impl From<ModuleExtensionPoint> for ExtensionPointDto {
    fn from(e: ModuleExtensionPoint) -> Self {
        Self {
            kind: e.kind,
            name: e.name,
            description: e.description,
            permission: e.permission,
            command: e.command,
            language: e.language,
        }
    }
}

impl<'a> From<&'a ManifestExtensionPoint> for ModuleExtensionPointSpec<'a> {
    fn from(e: &'a ManifestExtensionPoint) -> Self {
        Self {
            kind: &e.kind,
            name: &e.name,
            description: e.description.as_deref(),
            permission: e.permission.as_deref(),
            command: e.command.as_deref(),
            language: e.language.as_deref(),
        }
    }
}
