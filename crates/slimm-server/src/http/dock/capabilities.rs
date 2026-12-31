// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Which host capabilities an install approves (decision 0023), split out of
//! `dock.rs` to hold the file budget.

use super::Manifest;
use super::manifest::web_app::WEB_APP;
use super::manifest::{NET_FETCH, call_audio};
use crate::arrange::Arrange as _;
use crate::http::AppState;
use crate::http::error::ApiError;
use crate::http::module_host;
use crate::store::{HookDecl, ModuleSchedule};

/// What an install that named no approvals keeps: the module's current host
/// capabilities that the new manifest still declares, except the ones whose
/// power a new build or a changed manifest could widen unseen: `message.post`,
/// `net.fetch`, `schedule`, `events`, `data.store` and `log.read` after a new build, `net.fetch` when its hosts
/// changed, `schedule` when its commands or intervals did, `events` when a subscription was added and
/// `data.store` when its cap grew or a table was added. Nothing is added.
pub(super) async fn carried_host_capabilities(
    state: &AppState,
    manifest: &Manifest,
) -> Result<Vec<String>, ApiError> {
    let Some(current) = state.store.installed_module(&manifest.id).await? else {
        return Ok(Vec::new());
    };
    // A new build gets no unseen power to post, dial out or run on a timer.
    let same_build = current.artifact_sha256 == manifest.artifact.sha256;
    let same_hosts = current.network_hosts == manifest.network.hosts;
    let same_schedules = same_schedules(&current.schedules, manifest);
    let no_new_subscriptions = manifest
        .platform
        .subscriptions
        .iter()
        .all(|s| current.subscriptions.contains(s));
    let data_not_widened = data_not_widened(&current.data_schema, manifest);
    let hooks_not_widened = hooks_not_widened(state, manifest).await?;
    let same_call_audio = same_call_audio(state, manifest).await?;
    let same_page = same_web_page(state, manifest).await?;
    Ok(current
        .approved_host_capabilities
        .into_iter()
        .filter(|c| manifest.capabilities.contains(c))
        .filter(|c| same_build || !REASKED_ON_NEW_BUILD.contains(&c.as_str()))
        .filter(|c| same_hosts || c != NET_FETCH)
        .filter(|c| same_schedules || c != "schedule")
        .filter(|c| no_new_subscriptions || c != "events")
        .filter(|c| data_not_widened || c != "data.store")
        .filter(|c| same_call_audio || c != "call.audio")
        .filter(|c| (same_build && same_page) || c != WEB_APP)
        .filter(|c| hooks_not_widened || !HOOK_CAPABILITIES.contains(&c.as_str()))
        .collect())
}

/// Capabilities whose approval does not survive a new artifact.
const REASKED_ON_NEW_BUILD: [&str; 9] = [
    "message.post",
    NET_FETCH,
    "schedule",
    "events",
    "data.store",
    "log.read",
    "interceptors",
    "permission.hook",
    "call.audio",
];

const HOOK_CAPABILITIES: [&str; 2] = ["interceptors", "permission.hook"];

/// Whether the manifest's `call_audio` words and permission are the ones approved.
async fn same_call_audio(state: &AppState, manifest: &Manifest) -> Result<bool, ApiError> {
    let had = state.store.module_manifest_json(&manifest.id).await?;
    let had = had.as_deref().and_then(call_audio::declared_in);
    Ok(had == manifest.call_audio)
}

/// Whether the web app the manifest declares is the one stored: same page, title, permission, player cap and shared data, or neither has one.
async fn same_web_page(state: &AppState, manifest: &Manifest) -> Result<bool, ApiError> {
    let had = state.store.module_web_app(&manifest.id).await?;
    Ok(match (had, &manifest.web_app) {
        (None, None) => true,
        (Some(had), Some(wanted)) => {
            had.sha256 == wanted.sha256
                && had.title == wanted.title
                && had.permission == wanted.permission
                && had.max_players == wanted.max_players
                && had.shared_data == wanted.shared_data
        }
        _ => false,
    })
}

/// The hooks `id` declared at its last install; empty for a module that has none.
pub(super) async fn held_hooks(state: &AppState, id: &str) -> Result<Vec<HookDecl>, ApiError> {
    Ok(state
        .store
        .module_hook_decls()
        .await?
        .remove(id)
        .unwrap_or_default())
}

/// Whether the manifest's hooks stand where the approved ones did and read no more.
async fn hooks_not_widened(state: &AppState, manifest: &Manifest) -> Result<bool, ApiError> {
    let had = held_hooks(state, &manifest.id).await?;
    Ok(manifest.platform.hooks.iter().all(|wanted| {
        had.iter().any(|old| {
            old.kind == wanted.kind
                && old.hook == wanted.hook
                && old.phase == wanted.phase
                && wanted.reads.iter().all(|r| old.reads.contains(r))
        })
    }))
}

/// Whether the manifest's `data` asks for no more than the approved one: not a larger cap, no new table or column, no newly unique or indexed column.
fn data_not_widened(current: &serde_json::Value, manifest: &Manifest) -> bool {
    let Some(wanted) = &manifest.data else {
        return true;
    };
    let Ok(had) = crate::module_runtime::validate_data_schema(current) else {
        return false;
    };
    wanted.max_mb <= had.max_mb
        && wanted.tables.iter().all(|t| {
            had.table(&t.name).is_some_and(|old| {
                t.columns.iter().all(|c| {
                    old.column(&c.name)
                        .is_some_and(|o| (o.unique || !c.unique) && (o.index || !c.index))
                })
            })
        })
}

fn same_schedules(current: &[ModuleSchedule], manifest: &Manifest) -> bool {
    let mut had: Vec<(&str, u32)> = current
        .iter()
        .map(|s| (s.command.as_str(), s.every_minutes))
        .collect();
    let mut now: Vec<(&str, u32)> = manifest
        .schedules
        .iter()
        .map(|s| (s.command.as_str(), s.every_minutes))
        .collect();
    had.arrange();
    now.arrange();
    had == now
}

/// `requested`, deduplicated, if every entry is a capability the manifest
/// declared and this host implements; anything else refuses the install rather
/// than quietly approving less than the admin asked for.
pub(super) fn approvable_host_capabilities(
    manifest: &Manifest,
    requested: &[String],
) -> Result<Vec<String>, ApiError> {
    let mut approved: Vec<String> = Vec::new();
    for capability in requested {
        let implemented = module_host::HOST_CAPABILITIES.contains(&capability.as_str());
        if !implemented || !manifest.capabilities.contains(capability) {
            return Err(ApiError::BadRequest(
                "cannot approve a capability the module does not declare or the host does not implement",
            ));
        }
        if !approved.contains(capability) {
            approved.push(capability.clone());
        }
    }
    Ok(approved)
}

/// Whether local network addresses are approved: only with `net.fetch`
/// approved and a manifest that asked for them. Omitted keeps an earlier
/// approval for the same hosts; asking for it where it cannot apply is refused.
pub(super) async fn local_network_approval(
    state: &AppState,
    manifest: &Manifest,
    approved_host: &[String],
    requested: Option<bool>,
) -> Result<bool, ApiError> {
    let applies = manifest.network.local && approved_host.iter().any(|c| c == NET_FETCH);
    match requested {
        Some(true) if !applies => Err(ApiError::BadRequest(
            "local network approval needs net.fetch approved and a manifest that asks for local addresses",
        )),
        Some(approved) => Ok(approved),
        None if !applies => Ok(false),
        None => Ok(state
            .store
            .installed_module(&manifest.id)
            .await?
            .is_some_and(|m| {
                m.local_network_approved && m.network_hosts == manifest.network.hosts
            })),
    }
}
