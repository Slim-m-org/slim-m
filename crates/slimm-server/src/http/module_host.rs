// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What a module run may reach through `slim.host_call`, per decision 0023.
//!
//! [`surface_for`] turns an installed module plus the invoking user into the
//! run's capability surface. Only a capability the manifest declared, the host
//! implements, and an admin approved at install is ever on it; a module with
//! none gets [`CapabilitySurface::Disabled`] and stays on the import-free ABI.
//!
//! `host_call` is a synchronous wasm import running on a blocking thread, so the
//! backends here `block_on` the async store from that thread. Each call is one
//! bounded query, and the per-run call budgets cap how many a run can make.

use std::sync::Arc;

use tokio::runtime::Handle;

use super::AppState;
use super::module_poster::ChannelPoster;
use crate::ids::{ChannelId, UserId};
use crate::module_runtime::{CapabilitySurface, KvBackend, KvError, MAX_ENTRIES, MAX_TOTAL_BYTES};
use crate::store::{InstalledModule, KvSetError, Store};

/// The capabilities this host implements behind `slim.host_call`. A manifest
/// may declare others (it is free text); none of them can ever be approved.
pub(crate) const HOST_CAPABILITIES: [&str; 12] = [
    "kv.store",
    "message.post",
    "net.fetch",
    "schedule",
    "events",
    "data.store",
    "log.read",
    "interceptors",
    "permission.hook",
    "call.audio",
    "room.state",
    "web.app",
];

/// Approved like the others, but a permission to be run, not a host call.
const NOT_HOST_CALLS: [&str; 7] = [
    "schedule",
    "events",
    "interceptors",
    "permission.hook",
    "call.audio",
    "room.state",
    "web.app",
];

/// Most keys a `list` returns; equal to the entry cap, so it is never truncated.
const LIST_LIMIT: i64 = MAX_ENTRIES as i64;

/// The host capabilities `module` may use: declared in its manifest, approved
/// by an admin, and implemented here. All three, or the capability is absent.
pub(crate) fn effective_capabilities(module: &InstalledModule) -> Vec<String> {
    module
        .approved_host_capabilities
        .iter()
        .filter(|c| HOST_CAPABILITIES.contains(&c.as_str()))
        .filter(|c| module.approved_capabilities.contains(c))
        .cloned()
        .collect()
}

/// Whether an admin approved `module` to run on its own timer.
pub(crate) fn schedule_approved(module: &InstalledModule) -> bool {
    effective_capabilities(module)
        .iter()
        .any(|c| c == "schedule")
}

/// Whether an admin approved `module` to hear voice calls as text (decision 0105).
pub(crate) fn call_audio_approved(module: &InstalledModule) -> bool {
    effective_capabilities(module)
        .iter()
        .any(|c| c == "call.audio")
}

/// Whether an admin approved `module` to read the durable logs, which it does as its own principal.
pub(crate) fn logs_approved(module: &InstalledModule) -> bool {
    effective_capabilities(module)
        .iter()
        .any(|c| c == "log.read")
}

/// The capability surface for one run of `module`, invoked by `user_id`.
/// Must be called from inside the tokio runtime that will drive the run.
///
/// `channel` is the channel the invoker ran the command from. Without one the
/// run is untrusted (a code block's text, or a caller that named no channel):
/// `message.post` stays approved but has no poster, so a call to it is refused
/// by name instead of the module being refused its import.
pub(crate) fn surface_for(
    state: &AppState,
    module: &InstalledModule,
    user_id: UserId,
    channel: Option<ChannelId>,
) -> CapabilitySurface {
    surface_posting_as(state, module, user_id, channel, false)
}

/// The surface for a run the host starts (an event or a timer): the module's
/// own principal in its schedule channel when it has one, else nowhere.
pub(crate) fn background_surface(
    state: &AppState,
    module: &InstalledModule,
    bot: UserId,
) -> CapabilitySurface {
    match module.schedule_channel_id {
        Some(channel) => scheduled_surface(state, module, bot, channel),
        None => surface_posting_as(state, module, bot, None, true),
    }
}

/// The surface for a scheduled run: it posts as the module's own principal
/// into the channel the admin chose, marked as a background post.
pub(crate) fn scheduled_surface(
    state: &AppState,
    module: &InstalledModule,
    bot: UserId,
    channel: ChannelId,
) -> CapabilitySurface {
    surface_posting_as(state, module, bot, Some(channel), true)
}

pub(super) fn surface_posting_as(
    state: &AppState,
    module: &InstalledModule,
    user_id: UserId,
    channel: Option<ChannelId>,
    background: bool,
) -> CapabilitySurface {
    let approved: Vec<String> = effective_capabilities(module)
        .into_iter()
        .filter(|c| !NOT_HOST_CALLS.contains(&c.as_str()))
        .collect();
    if approved.is_empty() {
        return CapabilitySurface::Disabled;
    }
    let handle = Handle::current();
    let kv = Arc::new(SqliteKv {
        store: state.store.clone(),
        handle: handle.clone(),
    });
    let fetches = approved.iter().any(|c| c == "net.fetch");
    let stores_data = approved.iter().any(|c| c == "data.store");
    let logs = approved.iter().any(|c| c == "log.read");
    let mut surface = CapabilitySurface::enabled(approved, module.id.clone(), kv);
    if stores_data {
        surface = surface.with_data(state.dock.module_data(state.store.modules_dir()));
    }
    if logs {
        surface = surface.with_logs(Arc::new(super::module_logs::SqliteLogs {
            store: state.store.clone(),
            handle: handle.clone(),
            principal: module.bot_user_id,
        }));
    }
    if fetches {
        surface = surface.with_fetcher(
            Arc::new(super::module_net::ReqwestFetcher::new(
                handle.clone(),
                module.local_network_approved,
            )),
            module.network_hosts.clone(),
        );
        surface = surface.with_secrets(Arc::new(StoredSecrets {
            store: state.store.clone(),
            handle: handle.clone(),
            module_id: module.id.clone(),
            declared: module.settings_schema.clone(),
        }));
    }
    let Some(channel) = channel else {
        return surface;
    };
    surface.with_poster(Arc::new(ChannelPoster {
        state: state.clone(),
        handle,
        module_id: module.id.clone(),
        module_name: module.name.clone(),
        background,
        user_id,
        mass_authority: module.bot_user_id,
        channel,
        reply_to: None,
        cut_to_fit: false,
    }))
}

/// Line breaks and tabs are ordinary text; any other invisible character is not.
pub(crate) fn hides_text(content: &str) -> bool {
    content
        .split(['\n', '\r', '\t'])
        .any(crate::hidden_chars::hides_text_outside_emoji)
}

/// The module's `secret` settings, read on demand from the host call's thread.
struct StoredSecrets {
    store: Store,
    handle: Handle,
    module_id: String,
    declared: Vec<crate::store::ModuleSettingDef>,
}

impl crate::module_runtime::SecretSource for StoredSecrets {
    fn secret(&self, key: &str) -> Option<String> {
        let is_secret = self
            .declared
            .iter()
            .any(|d| d.key == key && d.kind == crate::store::SettingKind::Secret);
        if !is_secret {
            return None;
        }
        self.handle
            .block_on(self.store.module_secret(&self.module_id, key))
    }

    fn hosts(&self, key: &str) -> Vec<String> {
        self.declared
            .iter()
            .find(|d| d.key == key)
            .map(|d| d.hosts.clone())
            .unwrap_or_default()
    }
}

struct SqliteKv {
    store: Store,
    handle: Handle,
}

impl KvBackend for SqliteKv {
    fn get(&self, module_id: &str, key: &str) -> Result<Option<String>, KvError> {
        self.handle
            .block_on(self.store.module_kv_get(module_id, key))
            .map_err(|_| KvError::Unavailable)
    }

    fn set(&self, module_id: &str, key: &str, value: &str) -> Result<(), KvError> {
        let outcome = self.handle.block_on(self.store.module_kv_set(
            module_id,
            key,
            value,
            MAX_ENTRIES as i64,
            MAX_TOTAL_BYTES as i64,
        ));
        match outcome {
            Ok(()) => Ok(()),
            Err(KvSetError::Full) => Err(KvError::Full),
            Err(KvSetError::Internal(_)) => Err(KvError::Unavailable),
        }
    }

    fn cas(
        &self,
        module_id: &str,
        key: &str,
        expect: Option<&str>,
        value: &str,
    ) -> Result<bool, KvError> {
        let outcome = self.handle.block_on(self.store.module_kv_cas(
            (module_id, key),
            expect,
            value,
            (MAX_ENTRIES as i64, MAX_TOTAL_BYTES as i64),
        ));
        match outcome {
            Ok(swapped) => Ok(swapped),
            Err(KvSetError::Full) => Err(KvError::Full),
            Err(KvSetError::Internal(_)) => Err(KvError::Unavailable),
        }
    }

    fn delete(&self, module_id: &str, key: &str) -> Result<(), KvError> {
        self.handle
            .block_on(self.store.module_kv_delete(module_id, key))
            .map_err(|_| KvError::Unavailable)
    }

    fn list(&self, module_id: &str) -> Result<Vec<String>, KvError> {
        self.handle
            .block_on(self.store.module_kv_keys(module_id, LIST_LIMIT))
            .map_err(|_| KvError::Unavailable)
    }
}
