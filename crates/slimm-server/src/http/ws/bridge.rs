// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the Discord-compatible gateway shares with this socket: the per-viewer
//! filter, presence and typing. Both sockets therefore show a bot the same things.

use tokio::sync::OwnedSemaphorePermit;

use super::authorization::{Authorization, authorize};
use super::permission_cache::PermissionCache;
use super::signals;
use crate::http::AppState;
use crate::hub::{Event, UserSocketGuard};
use crate::ids::{ChannelId, UserId};
use crate::permissions::Permissions;
use crate::store::{SessionContext, Store};

/// What one viewer is told about an event.
pub(crate) enum Shown {
    /// The native frame, as JSON.
    Frame(serde_json::Value),
    Nothing,
    /// Undecidable: the connection has to start over, or it would miss the event for good.
    Unknown,
}

/// One connection's view of the event stream.
#[derive(Default)]
pub(crate) struct EventFilter {
    cache: Option<PermissionCache>,
}

impl EventFilter {
    pub(crate) async fn show(
        &mut self,
        state: &AppState,
        ctx: &SessionContext,
        event: Event,
    ) -> Shown {
        let cache = self.cache.get_or_insert_with(PermissionCache::new);
        let (store, hub) = (&state.store, &state.hub);
        if let Event::WebhooksChanged { channel_id } = event {
            return webhooks_changed(store, ctx.user_id, channel_id).await;
        }
        match authorize(store, hub, &state.link_previews, ctx, cache, event).await {
            Authorization::Deliver(frame) => {
                serde_json::to_value(&*frame).map_or(Shown::Unknown, Shown::Frame)
            }
            Authorization::Withhold => Shown::Nothing,
            Authorization::Unknown => Shown::Unknown,
        }
    }
}

/// Told as the list of webhooks is read: by who manages them there and sees the channel.
async fn webhooks_changed(store: &Store, bot: UserId, channel: ChannelId) -> Shown {
    let is_theirs = async {
        let sees = store.has_permission(bot, channel, Permissions::VIEW_CHANNEL);
        anyhow::Ok(sees.await? && store.manages_webhooks(bot).await?)
    };
    match is_theirs.await {
        Ok(true) => Shown::Frame(serde_json::Value::Null),
        Ok(false) => Shown::Nothing,
        Err(_) => Shown::Unknown,
    }
}

/// Everything an open connection holds; dropping it announces the disconnect.
pub(crate) struct Online {
    _presence: signals::PresenceGuard,
    _slot: OwnedSemaphorePermit,
    _account: UserSocketGuard,
}

impl Online {
    /// Takes the slots a bot's connection needs; `None` when the server or the account is full.
    pub(crate) async fn claim(state: &AppState, ctx: &SessionContext) -> Option<Self> {
        if !state.hub.admit_memory() {
            return None;
        }
        let slot = state.hub.try_connect()?;
        let account = state.hub.try_hold_user_socket(ctx.user_id, true)?;
        let presence = signals::PresenceGuard::connect(
            state.hub.clone(),
            state.store.clone(),
            state.push.clone(),
            ctx.user_id,
            ctx.device_id,
            true,
        )
        .await;
        Some(Self {
            _presence: presence,
            _slot: slot,
            _account: account,
        })
    }
}

/// Shows `ctx` typing in `channel_id`, silently refused where they may not send.
pub(crate) async fn type_in(state: &AppState, ctx: &SessionContext, channel_id: uuid::Uuid) {
    let (store, hub) = (&state.store, &state.hub);
    signals::handle_typing(store, hub, &state.limiter, ctx, &channel_id.to_string()).await;
}

/// What an unauthenticated connection is counted under.
pub(crate) fn address(parts: &axum::http::request::Parts, state: &AppState) -> String {
    crate::http::extract::limit_key(parts, None, &state.limiter)
}
