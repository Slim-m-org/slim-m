// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The install step shared by every way a module reaches the Dock: a manifest
//! the admin reviewed and an artifact the manifest's sha256 vouches for. Where
//! the two came from (a registry or a package file) changes the provenance
//! recorded, never the checks.

use serde::Deserialize;
use sha2::{Digest, Sha256};

use super::capabilities::{
    approvable_host_capabilities, carried_host_capabilities, held_hooks, local_network_approval,
};
use super::dock_fetch::{fetch_artifact, fetch_web_page};
use super::keywords::ensure_slash_keywords_free;
use super::manifest::{self, Manifest};
use super::sources::Origin;
use super::wire::InstalledModuleDto;
use super::{Enabled, module_data};
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::http::{module_events, module_host};
use crate::hub::Event;
use crate::media::to_hex;
use crate::store::{
    DockProvenance, InstallModuleRequest, ModuleExtensionPointSpec, ModulePermissionSpec,
    ModuleRuntimeLimits, ModuleSchedule, WebPage,
};

/// A module's own files: the wasm and, when its manifest has a `web_app`, the page.
pub(super) struct Files {
    pub(super) wasm: Vec<u8>,
    pub(super) web: Option<Vec<u8>>,
}

/// Where the artifact bytes come from, already checked against the manifest's sha256 or about to be.
pub(super) enum ArtifactSource<'a> {
    /// A registry the install fetches from.
    Fetch {
        dock: &'a Enabled,
        origin: &'a Origin,
    },
    /// Files the caller already holds and has verified.
    Bytes(Files),
}

impl ArtifactSource<'_> {
    async fn files(self, manifest: &Manifest) -> Result<Files, ApiError> {
        let files = match self {
            Self::Fetch { dock, origin } => {
                let wasm = fetch_artifact(dock, origin, manifest).await?;
                let web = match &manifest.web_app {
                    Some(web_app) => Some(fetch_web_page(dock, origin, web_app).await?),
                    None => None,
                };
                Files { wasm, web }
            }
            Self::Bytes(files) => files,
        };
        match (&manifest.web_app, &files.web) {
            (Some(web_app), Some(page)) if to_hex(&Sha256::digest(page)) == web_app.sha256 => {
                Ok(files)
            }
            (None, None) => Ok(files),
            _ => Err(ApiError::UpstreamInvalid(
                "the module's web app does not match its manifest".to_owned(),
            )),
        }
    }
}

#[derive(Deserialize)]
pub(super) struct InstallRequest {
    /// The version the admin reviewed in the Dock before installing. Checked
    /// against the freshly re-fetched manifest's own `version` so a race
    /// with an upstream release cannot install something nobody reviewed.
    pub(super) version: String,
    /// The host capabilities the admin approved after seeing them listed
    /// (decision 0023). Each must be one the manifest declared and the host
    /// implements. Omitted keeps what was approved before, minus anything the
    /// new manifest no longer declares, and never adds one; an empty list
    /// withdraws every approval.
    #[serde(default)]
    pub(super) approved_host_capabilities: Option<Vec<String>>,
    /// The second, separate approval for `net.fetch` to reach local network
    /// addresses. Omitted keeps an earlier approval for the same hosts.
    #[serde(default)]
    pub(super) approve_local_network: Option<bool>,
    /// The `review_digest` of the manifest the admin was shown. Refused when
    /// the manifest has changed since, so consent is for what was reviewed.
    #[serde(default)]
    pub(super) reviewed_digest: Option<String>,
    /// The core permissions the admin approved for a connector's token; required for one.
    #[serde(default)]
    pub(super) approved_connector_permissions: Option<i64>,
    /// The admin's own password, needed only to approve a connector ADMINISTRATOR.
    #[serde(default)]
    pub(super) password: Option<String>,
    /// What the admin approved of a host-run connector's ask; required for one (decision 0134).
    #[serde(default)]
    pub(super) approved_host_run: Option<super::dock_host_run::HostRunApproval>,
}

/// Every app reads its module lists (commands, apps, panels, code runners) again on this.
pub(in crate::http) fn announce_modules_changed(state: &AppState) {
    state.hub.publish(Event::SpaceSettingsChanged);
}

/// Checks the admin's review and approvals against `manifest`, then stores the
/// module. `repo` is the provenance recorded: `None` is the official source.
pub(super) async fn install_manifest(
    state: &AppState,
    manifest: &Manifest,
    artifact: ArtifactSource<'_>,
    req: &InstallRequest,
    repo: Option<&str>,
    caller: &crate::store::SessionContext,
) -> Result<InstalledModuleDto, ApiError> {
    let changing = state.dock.changes.turn().await?;
    let id = manifest.id.as_str();
    if manifest.version != req.version {
        return Err(ApiError::Conflict(
            "the module's current version no longer matches the one requested; reopen it in the Dock",
        ));
    }
    if req
        .reviewed_digest
        .as_deref()
        .is_some_and(|reviewed| reviewed != manifest.review_digest())
    {
        return Err(ApiError::Conflict(
            "the module changed since you reviewed it; reopen it in the Dock",
        ));
    }
    if manifest.connector.is_some() {
        let installed =
            super::dock_connector::install(state, manifest, req, repo, caller, changing).await?;
        announce_modules_changed(state);
        return Ok(installed);
    }
    let installed_before = state.store.installed_module(id).await?;
    super::dock_connector::refuse_replacing_connector(installed_before.as_ref())?;
    let approved_host = match &req.approved_host_capabilities {
        Some(requested) => approvable_host_capabilities(manifest, requested)?,
        None => carried_host_capabilities(state, manifest).await?,
    };
    let local_network =
        local_network_approval(state, manifest, &approved_host, req.approve_local_network).await?;
    let network_hosts: &[String] = if approved_host.iter().any(|c| c == manifest::NET_FETCH) {
        &manifest.network.hosts
    } else {
        &[]
    };
    if installed_before.is_some_and(|m| m.enabled) {
        let keywords = manifest
            .extension_points
            .iter()
            .filter(|e| e.kind == "slash-command")
            .map(|e| e.name.as_str());
        ensure_slash_keywords_free(state, id, keywords).await?;
    }
    module_data::check(state, manifest, &approved_host).await?;
    let files = artifact.files(manifest).await?;

    let permissions: Vec<ModulePermissionSpec> = manifest
        .permissions
        .iter()
        .map(|p| ModulePermissionSpec {
            key: &p.key,
            name: &p.name,
            description: &p.description,
        })
        .collect();
    let extension_points: Vec<ModuleExtensionPointSpec> =
        manifest.extension_points.iter().map(Into::into).collect();
    let schedules: Vec<ModuleSchedule> = manifest
        .schedules
        .iter()
        .map(|s| ModuleSchedule {
            command: s.command.clone(),
            every_minutes: s.every_minutes,
        })
        .collect();
    let runtime_limits = ModuleRuntimeLimits {
        memory_mb: manifest.runtime.limits.memory_mb,
        wall_ms: manifest.runtime.limits.wall_ms,
        fuel: manifest.runtime.limits.fuel,
    };
    let installed =
        state
            .store
            .install_module_from_dock(
                InstallModuleRequest {
                    id: &manifest.id,
                    name: &manifest.name,
                    version: &manifest.version,
                    artifact_sha256: &manifest.artifact.sha256,
                    approved_capabilities: &manifest.capabilities,
                    runtime_limits: &runtime_limits,
                    permissions: &permissions,
                    extension_points: &extension_points,
                },
                &files.wasm,
                &DockProvenance {
                    host_capabilities: &approved_host,
                    source_repo: repo,
                    manifest_json: Some(&manifest.raw_json),
                    network_hosts,
                    local_network_approved: local_network,
                    schedules: &schedules,
                    platform: &manifest.platform,
                    web_page: manifest.web_app.as_ref().zip(files.web.as_deref()).map(
                        |(w, bytes)| WebPage {
                            title: &w.title,
                            permission: w.permission.as_deref(),
                            max_players: w.max_players,
                            shared_data: w.shared_data,
                            sha256: &w.sha256,
                            bytes,
                        },
                    ),
                },
            )
            .await?;
    module_data::apply(state, manifest, &approved_host).await?;
    state.dock.slot_cache().invalidate_module(&installed.id);
    crate::http::module_rooms::end_module(state, &installed.id);
    let installed = if module_host::schedule_approved(&installed)
        || module_events::events_approved(&installed)
        || module_host::logs_approved(&installed)
    {
        state
            .store
            .ensure_module_bot(&installed.id, &installed.name)
            .await?;
        state
            .store
            .installed_module(&installed.id)
            .await?
            .ok_or(ApiError::Internal)?
    } else {
        installed
    };
    let hooks = held_hooks(state, &installed.id).await?;
    announce_modules_changed(state);
    Ok(InstalledModuleDto::from(installed).with_hooks(&hooks))
}
