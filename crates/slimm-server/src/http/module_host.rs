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
use uuid::Uuid;

use super::AppState;
use super::channel_slow_mode::enforce_slow_mode;
use super::messages::validate_content;
use super::module_hooks::{Action, Draft, HookPoint, check_permission, intercept};
use super::module_output_fit::fit;
use crate::hidden_chars::strip_reading_rewrites;
use crate::hub::{Event, MessageEvent};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::module_runtime::{
    CapabilitySurface, KvBackend, KvError, MAX_ENTRIES, MAX_TOTAL_BYTES, MessagePoster, PostRefused,
};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{InstalledModule, KvSetError, ModuleStamp, NewMessage, Sending, Store, Wake};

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
/// Charged against the module as a whole for every post; see [`Class::ModulePost`].
const MODULE_WIDE_POST_COST: f64 = 0.25;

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

/// Posts what a slash command printed as the member who ran it, labelled as the
/// module's so the output can never pass for the member's own words. `@everyone` reaches
/// only when the member and the module's principal both hold `MENTION_EVERYONE`.
pub(crate) async fn post_command_output(
    state: &AppState,
    module: &InstalledModule,
    (user_id, channel): (UserId, ChannelId),
    (content, reply_to): (&str, Option<MessageId>),
) -> Result<MessageId, PostRefused> {
    ChannelPoster {
        state: state.clone(),
        handle: Handle::current(),
        module_id: module.id.clone(),
        module_name: module.name.clone(),
        background: false,
        user_id,
        mass_authority: module.bot_user_id,
        channel,
        reply_to,
        cut_to_fit: true,
    }
    .post_async(None, content)
    .await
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

/// Posts as `user_id`, the user who invoked the module, and never as anyone
/// the module names.
struct ChannelPoster {
    state: AppState,
    handle: Handle,
    module_id: String,
    /// Recorded with each post so clients can mark it; the module cannot choose it.
    module_name: String,
    /// No person invoked the run, so the post is the module's own.
    background: bool,
    user_id: UserId,
    /// Whose `MENTION_EVERYONE` the module's text is judged by besides the poster's: its own principal.
    mass_authority: Option<UserId>,
    /// The one channel this run may post into: where the command was invoked.
    channel: ChannelId,
    /// The message a slash command's output answers, if the member was replying.
    reply_to: Option<MessageId>,
    /// A command's output is cut to a message's length; a module's own post that long is refused.
    cut_to_fit: bool,
}

impl MessagePoster for ChannelPoster {
    fn post(&self, channel_id: Option<&str>, content: &str) -> Result<String, PostRefused> {
        self.handle
            .block_on(self.post_async(channel_id, content))
            .map(|id| id.to_string())
    }
}

impl ChannelPoster {
    /// The same checks a first-party send makes, evaluated for the invoking
    /// user, so a module can post exactly where that user could. A missing
    /// channel and a denied one are refused identically.
    async fn post_async(
        &self,
        named: Option<&str>,
        content: &str,
    ) -> Result<MessageId, PostRefused> {
        let state = &self.state;
        let channel_id = self.channel;
        if let Some(named) = named {
            let named = Uuid::parse_str(named)
                .map(ChannelId)
                .map_err(|_| PostRefused("invalid channel_id"))?;
            if named != channel_id {
                return Err(PostRefused(
                    "message.post can only post in the channel the command was run from",
                ));
            }
        }
        let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
        match state
            .store
            .has_permission(self.user_id, channel_id, needed)
            .await
        {
            Ok(true) => {}
            Ok(false) => return Err(PostRefused("not permitted to post in that channel")),
            Err(_) => return Err(PostRefused("message.post is unavailable")),
        }
        if !self.background {
            check_permission(state, self.user_id, (Action::MessageSend, Some(channel_id)))
                .await
                .map_err(|_| PostRefused("a hook on this server refused that message"))?;
        }
        self.charge_rate_limits()?;
        if hides_text(content) {
            return Err(PostRefused("content contains hidden characters"));
        }
        let content = strip_reading_rewrites(content);
        let mut expanded =
            super::module_mentions::expand(state, &self.module_id, channel_id, &content).await;
        if self.cut_to_fit {
            expanded = fit(expanded);
        }
        let tokened = expanded.named();
        let content = &*validate_content(&expanded.text, false)
            .map_err(|_| PostRefused("content is empty or too long"))?;
        let slow_mode_window_ms = enforce_slow_mode(state, channel_id, self.user_id)
            .await
            .map_err(|_| PostRefused("slow mode is active in that channel"))?;

        let id = MessageId::generate();
        let intercepted = intercept(
            state,
            &Draft {
                point: HookPoint::PreSend,
                channel_id,
                actor: self.user_id,
                reply_to: self.reply_to,
                content: Some(content),
                carries_more: false,
                own_module: Some(&self.module_id),
            },
        )
        .await
        .map_err(|_| PostRefused("a hook on this server refused that message"))?;
        let content = intercepted.text(content);
        let mut message = NewMessage::plain(channel_id, self.user_id, id, content);
        message.reply_to_id = self.reply_to;
        let stamp = ModuleStamp {
            module_id: &self.module_id,
            module_name: &self.module_name,
            background: self.background,
        };
        let mass_authority = self.mass_authority_in(channel_id).await;
        let wake = Wake {
            mass_authority,
            ..Wake::default()
        };
        let presence = state.hub.presence();
        let wake = state
            .push
            .owed(wake, (channel_id, content), (&state.store, &presence))
            .await;
        let sending = Sending {
            slow_mode_window_ms,
            wake,
        };
        let sent = state
            .store
            .send_module_message_with_slow_mode(message, &stamp, sending)
            .await
            .map_err(|_| PostRefused("message.post is unavailable"))?;

        intercepted.save_annotations(state, id).await;
        // Committed with its attribution; nothing below may fail the call, or a retry duplicates it.
        self.fan_out(&sent.message, &tokened, mass_authority).await;
        Ok(id)
    }

    /// The module's principal as mass authority, only while the poster also holds `MENTION_EVERYONE` there.
    async fn mass_authority_in(&self, channel_id: ChannelId) -> Option<UserId> {
        let principal = self.mass_authority?;
        let poster_may = self
            .state
            .store
            .has_permission(self.user_id, channel_id, Permissions::MENTION_EVERYONE)
            .await
            .unwrap_or(false);
        poster_may.then_some(principal)
    }

    /// Best-effort delivery of a message that is already stored and attributed.
    async fn fan_out(
        &self,
        message: &crate::store::Message,
        tokened: &[UserId],
        mass_authority: Option<UserId>,
    ) {
        let state = &self.state;
        let id = message.id;
        let embeds = match state.store.embeds_for_messages(&[id]).await {
            Ok(rows) => rows.into_iter().next().map(|(_, e)| e).unwrap_or_default(),
            Err(err) => {
                tracing::warn!(%err, "module post: could not reload embeds");
                Vec::new()
            }
        };
        if let Err(err) = super::message_mentions::resolve_and_store_under(
            state,
            message.channel_id,
            (self.user_id, mass_authority),
            id,
            &message.content,
            (None, tokened),
            None,
        )
        .await
        {
            tracing::warn!(%err, "module post: mention resolution failed");
        }
        super::read_sync::advance_for_author(state, self.user_id, message).await;
        state.hub.publish(Event::Message(MessageEvent::Created {
            message: Arc::new(message.clone()),
            attachments: Arc::new(Vec::new()),
            forwarded: None,
            app_surface: None,
            code_run: None,
            poll: None,
            embeds: Arc::new(embeds),
            call: None,
            components: Arc::new(Vec::new()),
            lookups: Default::default(),
        }));
        state.push.notify_message(
            state.store.clone(),
            crate::push::SentMessage {
                channel_id: message.channel_id,
                author_id: self.user_id,
                message_id: id,
                seq: message.seq,
                content: message.content.clone(),
                presence: state.hub.presence(),
                reply_ping: None,
                mass_authority,
                mention_only: None,
            },
        );
        super::threads::notify_reply(state, message.channel_id).await;
    }

    fn charge_rate_limits(&self) -> Result<(), PostRefused> {
        let limiter = &self.state.limiter;
        let per_user = format!("mu:{}:{}", self.module_id, self.user_id);
        let module_wide = format!("m:{}", self.module_id);
        if limiter.check(Class::ModulePost, &per_user)
            && limiter.check_weighted(Class::ModulePost, &module_wide, MODULE_WIDE_POST_COST)
        {
            Ok(())
        } else {
            Err(PostRefused("message.post rate limit reached"))
        }
    }
}
