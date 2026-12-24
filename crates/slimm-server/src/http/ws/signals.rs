// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Presence and typing glue for one WebSocket connection: the connect and
//! disconnect bookkeeping presence needs, and the inbound typing-frame
//! handling. Split out of `super` (the envelope and connection loop) so that
//! file stays focused on the wire protocol itself.

use super::frames::ServerFrame;
use crate::hub::{Event, Hub, PresenceChange};
use crate::ids::{ChannelId, DeviceId, UserId};
use crate::permissions::Permissions;
use crate::presence::{self, DeviceKind, Status, Visibility};
use crate::push::PushSender;
use crate::ratelimit::{Class, RateLimiter};
use crate::sleep::{parking::Standing, work};
use crate::store::{SessionContext, Store, now_ms};
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

/// Ensures a disconnect is always recorded and published, no matter which
/// branch of the read loop in `super::serve` causes it to return: a `Drop`
/// impl runs on every exit path, including an early `return` or a panic
/// unwind, the way an explicit call at the bottom of the function could not.
pub(super) struct PresenceGuard {
    hub: Hub,
    store: Store,
    push: PushSender,
    user_id: UserId,
    device_id: DeviceId,
    kind: DeviceKind,
    connection: u64,
    idle_watch: tokio::task::AbortHandle,
    is_told_idle: Arc<AtomicBool>,
    /// Somebody else holds this person's place, so nobody is told that they left.
    leaves_quietly: bool,
}

/// What a connection reported about its screen, with the times by the clock on the wall.
#[derive(Default, Serialize, Deserialize)]
pub(super) struct Viewing {
    channels: Option<(Vec<uuid::Uuid>, i64)>,
    active_at: Option<i64>,
}

/// What is known of a person as their socket comes.
struct Arrival {
    is_active: bool,
    last_active_at: Option<i64>,
    is_told_idle: bool,
}

fn since(at_ms: i64) -> Duration {
    Duration::from_millis(u64::try_from(now_ms() - at_ms).unwrap_or(0))
}

fn on_the_wall(at: Instant) -> i64 {
    now_ms() - at.elapsed().as_millis() as i64
}

impl PresenceGuard {
    /// Records a new live connection for `user_id` and publishes a change if
    /// this is their first (see [`crate::presence::PresenceTracker::connect`]).
    /// The returned guard must be held for the connection's whole lifetime.
    pub(super) async fn connect(
        hub: Hub,
        store: Store,
        push: PushSender,
        user_id: UserId,
        device_id: DeviceId,
        active: bool,
    ) -> Self {
        let arrival = Arrival {
            is_active: active,
            last_active_at: None,
            is_told_idle: false,
        };
        let (guard, first) = Self::open((hub, store, push), user_id, device_id, arrival).await;
        // Published even when hidden: delivery withholds it from everyone but the account's own sockets.
        if first {
            guard.hub.publish(Event::presence_changed(user_id));
        }
        guard
    }

    /// A socket the front door held while no server ran: nobody is told, because nobody saw it go.
    pub(super) async fn take_up(state: &super::AppState, standing: &Standing) -> Self {
        let arrival = Arrival {
            is_active: false,
            last_active_at: Some(standing.last_active_at),
            is_told_idle: standing.is_told_idle,
        };
        let with = (state.hub.clone(), state.store.clone(), state.push.clone());
        let opened = Self::open(with, standing.user_id(), standing.device_id(), arrival);
        opened.await.0
    }

    /// The connection's bookkeeping, and whether others see a difference.
    async fn open(
        (hub, store, push): (Hub, Store, PushSender),
        user_id: UserId,
        device_id: DeviceId,
        arrival: Arrival,
    ) -> (Self, bool) {
        let kind = store.device_kind(device_id).await;
        let first = hub.presence().connect_as(user_id, kind, arrival.is_active);
        if let Some(at) = arrival.last_active_at {
            hub.presence().was_active(user_id, since(at));
        }
        // Fill the cache without clobbering a concurrent visibility change (see load_visibility).
        if let Ok(Some(visibility)) = store.presence_visibility(user_id).await {
            hub.presence().load_visibility(user_id, visibility);
        }
        let is_told_idle = Arc::new(AtomicBool::new(arrival.is_told_idle));
        let watch = watch_idle(hub.clone(), store.clone(), user_id, is_told_idle.clone());
        let idle_watch = tokio::spawn(watch).abort_handle();
        let connection = hub.presence().viewing().new_connection();
        hub.presence()
            .viewing()
            .sockets()
            .opened(user_id, device_id);
        let guard = Self {
            hub,
            store,
            push,
            user_id,
            device_id,
            kind,
            connection,
            idle_watch,
            is_told_idle,
            leaves_quietly: false,
        };
        (guard, first)
    }

    /// Who this is and what others were last told about them.
    pub(super) fn standing(&self) -> Standing {
        let inactive = self.hub.presence().inactive_for(self.user_id);
        Standing {
            user: self.user_id.0,
            device: self.device_id.0,
            last_active_at: now_ms() - inactive.unwrap_or_default().as_millis() as i64,
            is_told_idle: self.is_told_idle.load(Ordering::Acquire),
        }
    }

    /// Ends without telling anybody or writing it down.
    pub(super) fn leave_quietly(mut self) {
        self.leaves_quietly = true;
    }

    pub(super) fn viewing(&self) -> Viewing {
        let reports = self.hub.presence().viewing();
        let (open, active) = reports.reported_by(self.user_id, self.connection);
        Viewing {
            channels: open.map(|(channels, at)| {
                let channels = channels.into_iter().map(|channel| channel.0).collect();
                (channels, on_the_wall(at))
            }),
            active_at: active.map(on_the_wall),
        }
    }

    /// Takes over what the same socket reported to an earlier server, as old as it is by now.
    pub(super) fn go_on_viewing(&self, reported: Viewing) {
        let (user, device, connection) = (self.user_id, self.device_id, self.connection);
        let viewing = self.hub.presence().viewing();
        // Older than this machine is up: long lapsed.
        let instant = |at| Instant::now().checked_sub(since(at));
        if let Some((channels, at)) = reported.channels
            && let Some(at) = instant(at)
        {
            let channels = channels.into_iter().map(ChannelId).collect();
            viewing.set_at(user, device, connection, channels, at);
        }
        if let Some(at) = reported.active_at.and_then(instant) {
            viewing.mark_active_at(user, device, connection, at);
        }
    }

    /// This connection's id in the viewing trackers and the board registry.
    pub(super) fn connection(&self) -> u64 {
        self.connection
    }

    /// Records which channels this connection reports as open and focused.
    ///
    /// Unparseable ids are skipped and the list is capped: it only ever
    /// shortens this account's own push, so a bad frame costs nothing else.
    pub(super) fn set_viewing(&self, channel_ids: &[String], active: bool) {
        let channels = channel_ids
            .iter()
            .take(crate::viewing::MAX_VIEWED_CHANNELS)
            .filter_map(|raw| uuid::Uuid::parse_str(raw).ok())
            .map(ChannelId)
            .collect();
        let viewing = self.hub.presence().viewing();
        viewing.set(self.user_id, self.device_id, self.connection, channels);
        if active {
            viewing.mark_active(self.user_id, self.device_id, self.connection);
        }
    }
}

impl PresenceGuard {
    /// A device whose last socket closed is no longer in front of the user, whatever it last reported.
    fn release_device(&self) {
        let viewing = self.hub.presence().viewing();
        if !viewing.sockets().closed(self.user_id, self.device_id) || self.leaves_quietly {
            return;
        }
        viewing.clear_device(self.user_id, self.device_id);
        // The report that a phone left the screen can be lost with its connection.
        self.push.phone_left_or_reported(self.user_id);
        let Ok(runtime) = tokio::runtime::Handle::try_current() else {
            return;
        };
        let (store, user_id, device_id) = (self.store.clone(), self.user_id, self.device_id);
        let sockets = viewing.sockets().clone();
        let closed_at = now_ms();
        let counted = work::task("last_online");
        runtime.spawn(async move {
            let _counted = counted;
            if let Err(error) = store.stamp_last_online(user_id, closed_at).await {
                tracing::warn!(?error, "could not stamp when an account was last online");
            }
            if let Err(error) = store
                .report_socket_closed_unless_reopened(&sockets, user_id, device_id, closed_at)
                .await
            {
                tracing::warn!(
                    ?error,
                    "could not record a closed socket against its device"
                );
            }
        });
    }
}

impl Drop for PresenceGuard {
    fn drop(&mut self) {
        self.idle_watch.abort();
        self.hub
            .presence()
            .viewing()
            .forget_connection(self.user_id, self.connection);
        self.hub.canvas_viewers().remove_connection(self.connection);
        self.release_device();
        let is_seen = self.hub.presence().disconnect_as(self.user_id, self.kind);
        if is_seen && !self.leaves_quietly {
            self.hub.publish(Event::presence_changed(self.user_id));
        }
    }
}

/// Announces `user_id` crossing the idle threshold, in either direction.
///
/// Idle is purely a function of elapsed time against `PresenceTracker`'s
/// clock, not an event anything publishes on its own, so nothing would ever
/// tell a live viewer it happened otherwise: a connection that goes quiet
/// would read as online forever to everyone already watching, until some
/// unrelated event happened to touch this user's row again. Runs for the
/// connection's whole lifetime and is aborted by `PresenceGuard`'s `Drop`.
///
/// A user with several live connections runs one of these per connection,
/// all polling the one shared idle clock those connections share; a
/// transition can be published more than once for the same instant, which
/// costs one `presence_visibility` lookup plus a re-derivation per receiving
/// connection, the same trade `Hub::publish`'s own callers accept elsewhere.
///
/// **Published only for [`Visibility::Online`], and that is a privacy
/// property rather than an optimisation.** [`presence::status_for`] ignores
/// `idle` entirely for the other three, so a frame here would carry no
/// information any viewer is allowed to act on - but it would still be a
/// frame, arriving exactly when a user who chose to appear offline went quiet
/// and again when they came back. An observer timestamping frames learns
/// their activity pattern from that alone, however correct the derived status
/// is. Connects and disconnects are withheld for the same reason, in
/// `change_status`.
async fn watch_idle(hub: Hub, store: Store, user_id: UserId, is_told_idle: Arc<AtomicBool>) {
    // Whoever is not back yet after a sleep would miss it.
    work::sockets_back().await;
    let mut ticks = tokio::time::interval(hub.idle_poll_interval());
    ticks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        ticks.tick().await;
        let now_idle = hub.presence().is_idle(user_id);
        if is_told_idle.swap(now_idle, Ordering::AcqRel) == now_idle {
            continue;
        }
        // Read per transition, not once: visibility can change mid-connection.
        if matches!(
            store.presence_visibility(user_id).await,
            Ok(Some(Visibility::Online))
        ) {
            hub.publish(Event::presence_changed(user_id));
        }
    }
}

/// Resolves what `viewer` may be told about `target`'s live presence.
///
/// `Ok(None)` only if `target`'s account is gone: a fan-out racing an account
/// deletion should not synthesize presence for it. `Err` means the store
/// could not answer at all, and is kept distinct from `Ok(None)` on purpose:
/// a caller with something to protect (see `authorize`'s typing branch in
/// `super`) must be able to fail closed on a blip without that blip reading
/// as an ordinary "account gone" answer.
pub(super) async fn presence_status(
    store: &Store,
    hub: &Hub,
    viewer: UserId,
    target: UserId,
) -> anyhow::Result<Option<Status>> {
    let visibility = visibility_of(store, hub, target).await?;
    Ok(visibility.map(|v| status_given(hub, viewer, target, v)))
}

/// `target`'s visibility for a published change: a cache miss shares one store read with every other connection.
pub(super) async fn change_visibility(
    store: &Store,
    hub: &Hub,
    change: &PresenceChange,
) -> anyhow::Result<Option<Visibility>> {
    match hub.presence().visibility(change.user_id) {
        Some(cached) => Ok(Some(cached)),
        None => change.stored_visibility(store).await,
    }
}

/// What `viewer` is told for a published change, or `None` when it must be withheld: a hidden user's connects, disconnects and activity stay silent, and only their own visibility switch is announced.
pub(super) fn change_status(
    hub: &Hub,
    viewer: UserId,
    change: &PresenceChange,
    visibility: Visibility,
) -> Option<Status> {
    let target = change.user_id;
    if visibility == Visibility::Hidden && viewer != target && !change.visibility_switch {
        return None;
    }
    Some(status_given(hub, viewer, target, visibility))
}

fn status_given(hub: &Hub, viewer: UserId, target: UserId, visibility: Visibility) -> Status {
    let tracker = hub.presence();
    presence::status_for(
        viewer,
        target,
        tracker.effective_visibility(target, visibility),
        tracker.is_connected(target),
        tracker.is_idle(target),
    )
}

/// `target`'s chosen visibility, from the presence cache or else the store; `None` when the account is gone.
pub(super) async fn visibility_of(
    store: &Store,
    hub: &Hub,
    target: UserId,
) -> anyhow::Result<Option<presence::Visibility>> {
    // A miss falls back to the exact store query this always made.
    match hub.presence().visibility(target) {
        Some(cached) => Ok(Some(cached)),
        None => store.presence_visibility(target).await,
    }
}

/// Whether `viewer` may be told that `target`'s typing ended.
///
/// Unlike the start, the stop is published by a timer that can fire after the
/// typer disconnected, when they read as offline to everyone; withholding it
/// then strands the indicator on every other client. Only a typer who chose
/// to appear offline stays withheld (their start was never announced), and a
/// store error fails closed as it does for the start.
pub(super) async fn may_hear_typing_stop(
    store: &Store,
    hub: &Hub,
    viewer: UserId,
    target: UserId,
) -> bool {
    if viewer == target {
        return true;
    }
    let visibility = match hub.presence().visibility(target) {
        Some(cached) => cached,
        None => match store.presence_visibility(target).await {
            Ok(Some(visibility)) => visibility,
            _ => return false,
        },
    };
    visibility != Visibility::Hidden
}

/// The frame telling a viewer `target`'s resolved status, and the activity
/// that status permits them to see. `visibility` is told only to the account it belongs to.
pub(super) fn presence_frame(
    hub: &Hub,
    viewer: UserId,
    target: UserId,
    (status, visibility): (Status, Visibility),
) -> ServerFrame {
    ServerFrame::PresenceChanged {
        user_id: target.to_string(),
        visibility: (viewer == target).then(|| visibility.as_str()),
        status: status.as_str().to_owned(),
        activities: hub.presence().activities_visible_at(target, status).into(),
        devices: hub.presence().device_names_visible_at(target, status),
    }
}

/// Accepts a typing refresh from `ctx`'s user for `channel_id`, if the rate
/// limiter and channel permissions allow it. Silent on every rejection:
/// typing is a low-stakes hint, not worth an error frame or closing the
/// socket over.
///
/// The permission bar is the same one a send would have to clear: viewing is
/// required so this cannot probe for a channel's existence, and sending is
/// required so a read-only member cannot show up as "about to post" somewhere
/// they could not.
pub(super) async fn handle_typing(
    store: &Store,
    hub: &Hub,
    limiter: &RateLimiter,
    ctx: &SessionContext,
    channel_id: &str,
) {
    let Ok(channel_id) = uuid::Uuid::parse_str(channel_id) else {
        return;
    };
    let channel_id = ChannelId(channel_id);

    if !limiter.check(Class::Typing, &format!("u:{}", ctx.user_id)) {
        return;
    }

    // Behind the limiter, so a typing flood cannot hammer the shared presence lock.
    hub.presence().touch(ctx.user_id);

    // Same bar a send would clear; see the note on this function.
    let needed = Permissions::VIEW_CHANNEL.union(Permissions::SEND_MESSAGES);
    match store.has_permission(ctx.user_id, channel_id, needed).await {
        Ok(true) => {}
        _ => return,
    }

    let (generation, is_new) = hub.typing().start(channel_id, ctx.user_id);
    if is_new {
        hub.publish(Event::TypingStarted {
            channel_id,
            user_id: ctx.user_id,
        });
    }

    // Self-expiry, one per refresh and a no-op once a later refresh bumps the
    // generation past this one (`crate::typing::TypingTracker::expire`).
    let hub = hub.clone();
    let ttl = hub.typing().ttl();
    let user_id = ctx.user_id;
    work::spawn("typing", async move {
        tokio::time::sleep(ttl).await;
        if hub.typing().expire(channel_id, user_id, generation) {
            hub.publish(Event::TypingStopped {
                channel_id,
                user_id,
            });
        }
    });
}
