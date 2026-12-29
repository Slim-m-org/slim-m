// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Posting what a module says: its own `message.post` calls and the output of
//! a slash command, both through the checks a member's message gets.

use std::sync::Arc;
use std::time::{Duration, Instant};

use tokio::runtime::Handle;
use uuid::Uuid;

use super::AppState;
use super::channel_slow_mode::enforce_slow_mode;
use super::error::ApiError;
use super::messages::validate_content;
use super::module_hooks::{Draft, HookPoint, Intercepted, guard_module_post};
use super::module_host::hides_text;
use super::module_output_fit::fit;
use crate::hidden_chars::strip_reading_rewrites;
use crate::hub::{Event, MessageEvent};
use crate::ids::{ChannelId, MessageId, UserId};
use crate::module_runtime::{HOOK_QUEUE_WAIT, MessagePoster, PostRefused};
use crate::permissions::Permissions;
use crate::ratelimit::Class;
use crate::store::{InstalledModule, ModuleStamp, NewMessage, SendRules, Wake};

/// Charged against the module as a whole for every post; see [`Class::ModulePost`].
const MODULE_WIDE_POST_COST: f64 = 0.25;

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
    .post_async(None, content, None)
    .await
}

/// Posts as `user_id`, the user who invoked the module, and never as anyone
/// the module names.
pub(super) struct ChannelPoster {
    pub(super) state: AppState,
    pub(super) handle: Handle,
    pub(super) module_id: String,
    /// Recorded with each post so clients can mark it; the module cannot choose it.
    pub(super) module_name: String,
    /// No person invoked the run, so the post is the module's own.
    pub(super) background: bool,
    pub(super) user_id: UserId,
    /// Whose `MENTION_EVERYONE` the module's text is judged by besides the poster's: its own principal.
    pub(super) mass_authority: Option<UserId>,
    /// The one channel this run may post into: where the command was invoked.
    pub(super) channel: ChannelId,
    /// The message a slash command's output answers, if the member was replying.
    pub(super) reply_to: Option<MessageId>,
    /// A command's output is cut to a message's length; a module's own post that long is refused.
    pub(super) cut_to_fit: bool,
}

impl MessagePoster for ChannelPoster {
    fn post(
        &self,
        channel_id: Option<&str>,
        content: &str,
        remaining: Duration,
    ) -> Result<String, PostRefused> {
        let deadline = Instant::now().checked_add(remaining);
        self.handle
            .block_on(self.post_async(channel_id, content, deadline))
            .map(|id| id.to_string())
    }
}

/// A post that passed every check, ready to be stored.
struct Checked {
    text: String,
    intercepted: Intercepted,
    /// The members its mention tokens named.
    tokened: Vec<UserId>,
    slow_mode_window_ms: Option<i64>,
}

const OUT_OF_TIME: PostRefused = PostRefused("the run's time is up, so nothing was posted");

impl ChannelPoster {
    /// Posts `content` once every check passed. Past `deadline`, when the module has already been
    /// given up on, nothing is stored; a write that has begun is never cut off halfway.
    async fn post_async(
        &self,
        named: Option<&str>,
        content: &str,
        deadline: Option<Instant>,
    ) -> Result<MessageId, PostRefused> {
        let state = &self.state;
        // Half of what the run has left, so a module told that it is busy still has time to act on it.
        let wait = deadline.map_or(HOOK_QUEUE_WAIT, |at| {
            (at.saturating_duration_since(Instant::now()) / 2).min(HOOK_QUEUE_WAIT)
        });
        let checks = self.check(named, content, wait);
        let checked = match deadline {
            Some(at) => tokio::time::timeout_at(at.into(), checks)
                .await
                .map_err(|_| OUT_OF_TIME)??,
            None => checks.await?,
        };
        let intercepted = &checked.intercepted;
        let text = intercepted.text(&checked.text);
        let mass_authority = self.mass_authority_in(self.channel).await;
        let wake = Wake {
            mass_authority,
            ..Wake::default()
        };
        let presence = state.hub.presence();
        let wake = state
            .push
            .owed(wake, (self.channel, text), (&state.store, &presence))
            .await;
        if deadline.is_some_and(|at| Instant::now() >= at) {
            return Err(OUT_OF_TIME);
        }
        let id = MessageId::generate();
        let mut message = NewMessage::plain(self.channel, self.user_id, id, text);
        message.reply_to_id = self.reply_to;
        let stamp = ModuleStamp {
            module_id: &self.module_id,
            module_name: &self.module_name,
            background: self.background,
        };
        let rules = SendRules {
            slow_mode_window_ms: checked.slow_mode_window_ms,
            read_by_author: true,
            hides_previews: false,
            wake,
        };
        let sent = state
            .store
            .send_module_message_with_slow_mode(message, &stamp, rules)
            .await
            .map_err(|_| PostRefused("message.post is unavailable"))?;
        // Before anything else is awaited, or it would undo a "mark as unread" made meanwhile.
        crate::read_announce::announce_author_read(&state.hub, self.user_id, &sent);

        intercepted.save_annotations(state, id).await;
        // Committed with its attribution; nothing below may fail the call, or a retry duplicates it.
        self.fan_out(&sent, &checked.tokened, mass_authority).await;
        Ok(id)
    }

    /// Whether the poster may write here right now. A missing channel and a denied one are refused identically.
    async fn require_may_post(&self) -> Result<(), PostRefused> {
        let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
        let store = &self.state.store;
        match store
            .has_permission(self.user_id, self.channel, needed)
            .await
        {
            Ok(true) => Ok(()),
            Ok(false) => Err(PostRefused("not permitted to post in that channel")),
            Err(_) => Err(PostRefused("message.post is unavailable")),
        }
    }

    /// The same checks a first-party send makes, evaluated for the invoking
    /// user, so a module can post exactly where that user could.
    async fn check(
        &self,
        named: Option<&str>,
        content: &str,
        wait: Duration,
    ) -> Result<Checked, PostRefused> {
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
        self.require_may_post().await?;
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

        let intercepted = guard_module_post(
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
            (!self.background, wait),
        )
        .await
        .map_err(|err| match err {
            ApiError::RateLimited { .. } => {
                PostRefused("the module host is busy; try again in a moment")
            }
            _ => PostRefused("a hook on this server refused that message"),
        })?;
        // The hooks may have taken seconds, long enough to be removed or timed out in.
        self.require_may_post().await?;
        Ok(Checked {
            text: content.to_owned(),
            intercepted,
            tokened,
            slow_mode_window_ms,
        })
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
        sent: &crate::store::Sent,
        tokened: &[UserId],
        mass_authority: Option<UserId>,
    ) {
        let state = &self.state;
        let message = &sent.message;
        let id = message.id;
        let embeds = match super::embeds::stored_embeds_of(state, &[id]).await {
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
        crate::thread_events::notify_reply(&state.store, &state.hub, message.channel_id).await;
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
