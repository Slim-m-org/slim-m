// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Ephemeral, in-memory presence: who currently has a live WebSocket, and the
//! one pure rule for what status a given viewer may be told about a given
//! user.
//!
//! Presence is derived from live connections, never self-reported, so a
//! client that crashes cannot stay "online" forever: the only way into
//! [`PresenceTracker`] is a connection actually opening, and the only way out
//! is that connection closing, which `http::ws::serve` guarantees runs on
//! every exit path with a drop guard. Nothing here is written to SQLite: a
//! row per heartbeat would be pure write amplification on an embedded
//! database for a value that is stale the instant it is read back after a
//! crash.
//!
//! The one thing that IS a durable user choice is [`Visibility`]: whether to
//! show up as online, away, or dnd, or to appear offline to everyone else
//! (`Hidden`). That preference lives in SQLite (`users.presence_visibility`,
//! migration 0008); [`crate::store::Store::presence_visibility`] reads it.
//!
//! [`status_for`] is the single place that decides what a viewer sees, and it
//! is deliberately the only place: every surface that exposes presence (the
//! REST batch lookup in `http::presence` and the WebSocket broadcast in
//! `http::ws`) calls this same function with the same inputs, so a hidden
//! user's real status has exactly one choke point to leak through rather than
//! one per surface.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};

use crate::ids::UserId;
use crate::presence_activity::{Activity, ActivityKind, ActivitySlots};
use crate::viewing::ViewingTracker;

mod device_sockets;
mod devices;
mod elsewhere;
mod heartbeat;

use devices::DeviceCounts;
pub use devices::DeviceKind;
use elsewhere::Screens;
pub use heartbeat::{
    BeatDue, BeatRecorded, DEFAULT_TTL as HEARTBEAT_DEFAULT_TTL, MAX_TTL as HEARTBEAT_MAX_TTL,
};

pub mod canvas_viewers;
pub mod held_cursors;
pub mod presence_activity;
pub mod typing;
pub mod viewing;
pub use device_sockets::DeviceSockets;

/// How long a connected user with no observed activity (an `active` frame, typing refresh, or a ping from a client that sends no `active`) shows as away rather than online.
/// Only affects the `Online` preference; Away, Dnd and Hidden already said what to show.
pub const IDLE_TIMEOUT: Duration = Duration::from_secs(10 * 60);

/// The status a user has durably chosen, independent of whether they are
/// connected right now. Persisted in `users.presence_visibility`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Visibility {
    #[default]
    Online,
    Away,
    Dnd,
    /// Appear offline to everyone else. The owner's decision record calls
    /// this presence's "hide/appear-offline option"; the user's own client
    /// still sees their true connection-derived state (see [`status_for`]).
    Hidden,
}

impl Visibility {
    pub const fn as_str(self) -> &'static str {
        match self {
            Visibility::Online => "online",
            Visibility::Away => "away",
            Visibility::Dnd => "dnd",
            Visibility::Hidden => "hidden",
        }
    }

    pub fn parse(value: &str) -> Option<Self> {
        Some(match value {
            "online" => Visibility::Online,
            "away" => Visibility::Away,
            "dnd" => Visibility::Dnd,
            "hidden" => Visibility::Hidden,
            _ => return None,
        })
    }
}

/// What a viewer is told a user's status is. Never `Hidden` on the wire: that
/// preference either renders as `Offline` (any other viewer) or resolves to
/// the real connection-derived status (the user viewing themselves); see
/// [`status_for`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Online,
    Away,
    Dnd,
    Offline,
}

impl Status {
    pub const fn as_str(self) -> &'static str {
        match self {
            Status::Online => "online",
            Status::Away => "away",
            Status::Dnd => "dnd",
            Status::Offline => "offline",
        }
    }
}

/// Resolves what `viewer` may be told about `target`'s presence.
///
/// `connected` and `idle` describe `target`'s live sockets, derived from
/// [`PresenceTracker`], never from anything a client asserts about itself.
/// The one asymmetry is deliberate: a target who chose [`Visibility::Hidden`]
/// is always `Offline` to anyone else, but sees their own true state, because
/// appear-offline is a decision to hide from other people, not from your own
/// client.
pub fn status_for(
    viewer: UserId,
    target: UserId,
    visibility: Visibility,
    connected: bool,
    idle: bool,
) -> Status {
    if !connected {
        return Status::Offline;
    }
    match visibility {
        Visibility::Hidden if viewer != target => Status::Offline,
        Visibility::Hidden => Status::Online,
        Visibility::Dnd => Status::Dnd,
        Visibility::Away => Status::Away,
        Visibility::Online if idle => Status::Away,
        Visibility::Online => Status::Online,
    }
}

/// Tracks, per user, how many live WebSocket connections are open and when
/// one last showed activity. Nothing here is itself a status: these are only
/// the connection facts [`status_for`] combines with a [`Visibility`] to
/// answer what a viewer sees.
#[derive(Clone)]
pub struct PresenceTracker {
    state: Arc<Mutex<HashMap<UserId, Entry>>>,
    visibility_writes: Arc<tokio::sync::Mutex<()>>,
    viewing: ViewingTracker,
}

struct Entry {
    connections: u32,
    last_active: Instant,
    /// The user's durable visibility choice, cached from SQLite for this
    /// connection's lifetime so authorizing a presence change reads it from
    /// memory instead of a per-viewer database round trip. `None` until the
    /// connection loads it; readers fall back to the store in that window.
    visibility: Option<Visibility>,
    /// What the user last said they are doing; dies with the entry.
    activities: ActivitySlots,
    /// Live sockets per kind of client, so a viewer can tell phone from desktop.
    devices: DeviceCounts,
    /// Which live sockets show another Space.
    screens: Screens,
    /// A REST heartbeat holding this entry open, counted among `connections`.
    beat: Option<heartbeat::Beat>,
}

impl Default for PresenceTracker {
    fn default() -> Self {
        Self::new()
    }
}

impl PresenceTracker {
    pub fn new() -> Self {
        Self {
            state: Arc::new(Mutex::new(HashMap::new())),
            visibility_writes: Arc::new(tokio::sync::Mutex::new(())),
            viewing: ViewingTracker::default(),
        }
    }

    /// The open-channel reports beside the connection counts, shared so the
    /// push path, which already carries a tracker, needs no extra handle.
    pub fn viewing(&self) -> ViewingTracker {
        self.viewing.clone()
    }

    /// Records a new live connection. Returns `true` if this is the user's
    /// first (a transition worth publishing); a second device connecting
    /// while the first is still live is not a change anyone needs telling
    /// about.
    pub fn connect(&self, user_id: UserId) -> bool {
        self.connect_at(user_id, Instant::now())
    }

    /// [`Self::connect`] with an explicit clock, so a test can drive idle
    /// timing deterministically instead of sleeping.
    pub fn connect_at(&self, user_id: UserId, now: Instant) -> bool {
        self.connect_kind_at(user_id, DeviceKind::Unknown, true, now)
    }

    /// [`Self::connect`] naming the client's kind; true when presence visibly changed (first socket, or a kind not yet connected).
    /// `active` is false only for a client that reports activity itself and says nobody is at the device, so a reconnect after sleep is not use.
    pub fn connect_as(&self, user_id: UserId, kind: DeviceKind, active: bool) -> bool {
        self.connect_kind_at(user_id, kind, active, Instant::now())
    }

    fn connect_kind_at(
        &self,
        user_id: UserId,
        kind: DeviceKind,
        active: bool,
        now: Instant,
    ) -> bool {
        let mut state = lock(&self.state);
        let arrived_idle = now.checked_sub(IDLE_TIMEOUT).unwrap_or(now);
        let entry = state.entry(user_id).or_insert(Entry {
            connections: 0,
            last_active: if active { now } else { arrived_idle },
            visibility: None,
            activities: ActivitySlots::default(),
            devices: DeviceCounts::default(),
            screens: Screens::default(),
            beat: None,
        });
        let before = entry.devices.signature();
        entry.connections += 1;
        entry.devices.add(kind);
        if active {
            entry.last_active = now;
        }
        entry.connections == 1 || before != entry.devices.signature()
    }

    /// Records a connection closing. Returns `true` if that was the user's
    /// last live connection.
    pub fn disconnect(&self, user_id: UserId) -> bool {
        self.disconnect_as(user_id, DeviceKind::Unknown)
    }

    /// [`Self::disconnect`] naming the closing client's kind. Returns `true`
    /// when presence visibly changed: the last socket, or the last of a kind.
    pub fn disconnect_as(&self, user_id: UserId, kind: DeviceKind) -> bool {
        let mut state = lock(&self.state);
        let Some(entry) = state.get_mut(&user_id) else {
            return false;
        };
        let before = entry.devices.signature();
        entry.connections = entry.connections.saturating_sub(1);
        entry.devices.remove(kind);
        if entry.connections == 0 {
            state.remove(&user_id);
            true
        } else {
            before != entry.devices.signature()
        }
    }

    /// Marks a connected user as recently active, resetting the idle clock.
    /// Returns `true` when that ended an idle spell.
    pub fn touch(&self, user_id: UserId) -> bool {
        let was_idle = self.is_idle(user_id);
        self.touch_at(user_id, Instant::now());
        was_idle
    }

    /// [`Self::touch`] with an explicit clock.
    pub fn touch_at(&self, user_id: UserId, now: Instant) {
        if let Some(entry) = lock(&self.state).get_mut(&user_id) {
            entry.last_active = now;
        }
    }

    /// Authoritatively caches `user_id`'s visibility choice, if connected. The
    /// visibility endpoint calls this the instant a user changes their choice,
    /// so it always overwrites. A no-op when not connected: nothing off a live
    /// connection needs it, and the entry is created and removed with the
    /// connection.
    pub fn set_visibility(&self, user_id: UserId, visibility: Visibility) {
        if let Some(entry) = lock(&self.state).get_mut(&user_id) {
            entry.visibility = Some(visibility);
        }
    }

    /// Fills in `user_id`'s cached visibility on connect, but only if nothing
    /// is cached yet. A concurrent [`Self::set_visibility`] from the endpoint
    /// is the authoritative choice; a connect whose store read raced ahead of
    /// that write must never clobber it back to the stale value.
    pub fn load_visibility(&self, user_id: UserId, visibility: Visibility) {
        if let Some(entry) = lock(&self.state).get_mut(&user_id) {
            entry.visibility.get_or_insert(visibility);
        }
    }

    /// True when `user_id` is connected and cached as appearing offline, so a
    /// caller about to announce a change knows the frame's existence would leak.
    pub fn is_hidden(&self, user_id: UserId) -> bool {
        self.visibility(user_id) == Some(Visibility::Hidden)
    }

    /// Serialises visibility writes, so the store and the cache cannot be set in opposite orders by racing toggles.
    pub async fn lock_visibility_writes(&self) -> tokio::sync::OwnedMutexGuard<()> {
        Arc::clone(&self.visibility_writes).lock_owned().await
    }

    /// `user_id`'s cached visibility, or `None` when it is not connected or
    /// has not loaded yet - the caller then reads the durable value from the
    /// store, so a miss is exactly the old behaviour, never a wrong answer.
    pub fn visibility(&self, user_id: UserId) -> Option<Visibility> {
        lock(&self.state).get(&user_id).and_then(|e| e.visibility)
    }

    /// Sets the slot of `activity`'s kind, for the server's own Steam poller.
    /// Returns whether anything changed, so an unchanged repeat is not
    /// re-announced; a user with no live socket has nowhere to hold it.
    pub fn set_activity(&self, user_id: UserId, activity: Activity) -> bool {
        self.with_slots(user_id, |slots| slots.set(activity))
    }

    /// Empties the `kind` slot. Returns whether anything changed.
    pub fn clear_activity(&self, user_id: UserId, kind: ActivityKind) -> bool {
        self.with_slots(user_id, |slots| slots.clear(kind))
    }

    /// What the user is doing right now, playing first, before any
    /// viewer-side hiding. For the server's own Steam poller, never for a
    /// response to a viewer.
    pub fn activities(&self, user_id: UserId) -> Vec<Activity> {
        lock(&self.state)
            .get(&user_id)
            .map(|e| e.activities.to_vec())
            .unwrap_or_default()
    }

    /// Applies what a client sent to the slot of its kind. A Steam activity
    /// the server set stays: only the poller ends it. Returns whether
    /// anything changed.
    pub fn set_client_activity(&self, user_id: UserId, activity: Activity) -> bool {
        self.with_slots(user_id, |slots| slots.set_from_client(activity))
    }

    /// Clears what a client set: one `kind`, or both when `None`. The Steam
    /// slot stays. Returns whether anything changed.
    pub fn clear_client_activity(&self, user_id: UserId, kind: Option<ActivityKind>) -> bool {
        self.with_slots(user_id, |slots| slots.clear_from_client(kind))
    }

    fn with_slots(&self, user_id: UserId, f: impl FnOnce(&mut ActivitySlots) -> bool) -> bool {
        lock(&self.state)
            .get_mut(&user_id)
            .is_some_and(|entry| f(&mut entry.activities))
    }

    /// What a viewer may be told `target` is doing: nothing whenever `status`
    /// (already resolved by [`status_for`]) reads offline, which is how a
    /// hidden user's activity stays hidden through the same choke point.
    pub fn activities_visible_at(&self, target: UserId, status: Status) -> Vec<Activity> {
        if status == Status::Offline {
            return Vec::new();
        }
        self.activities(target)
    }

    /// Everyone with a live connection right now, whatever they chose to show.
    pub fn connected_ids(&self) -> Vec<UserId> {
        lock(&self.state).keys().copied().collect()
    }

    pub fn is_connected(&self, user_id: UserId) -> bool {
        lock(&self.state).contains_key(&user_id)
    }

    /// Whether a WebSocket of this server's own is open for them; a heartbeat alone is not one.
    pub fn has_socket(&self, user_id: UserId) -> bool {
        let state = lock(&self.state);
        state
            .get(&user_id)
            .is_some_and(|entry| entry.connections > u32::from(entry.beat.is_some()))
    }

    /// How long ago a connected user was last active.
    pub(crate) fn inactive_for(&self, user_id: UserId) -> Option<Duration> {
        let state = lock(&self.state);
        state.get(&user_id).map(|entry| entry.last_active.elapsed())
    }

    /// Takes over that `user_id` was active `ago`, as another process last saw it.
    pub(crate) fn was_active(&self, user_id: UserId, ago: Duration) {
        if let Some(entry) = lock(&self.state).get_mut(&user_id) {
            let at = Instant::now().checked_sub(ago);
            entry.last_active = at.map_or(entry.last_active, |at| at.max(entry.last_active));
        }
    }

    /// In how long somebody first turns idle; `None` when nobody will, or nobody else is here to see it.
    /// `told_within` is how much later it may be noticed.
    pub(crate) fn next_idle(&self, told_within: Duration) -> Option<Duration> {
        let state = lock(&self.state);
        if state.len() < 2 {
            return None;
        }
        let shown = state
            .values()
            .filter(|entry| entry.visibility.unwrap_or_default() == Visibility::Online);
        shown
            .filter_map(|entry| {
                (IDLE_TIMEOUT + told_within).checked_sub(entry.last_active.elapsed())
            })
            .min()
    }

    pub fn is_idle(&self, user_id: UserId) -> bool {
        self.is_idle_at(user_id, Instant::now())
    }

    /// [`Self::is_idle`] with an explicit clock.
    pub fn is_idle_at(&self, user_id: UserId, now: Instant) -> bool {
        lock(&self.state)
            .get(&user_id)
            .map(|entry| now.duration_since(entry.last_active) >= IDLE_TIMEOUT)
            .unwrap_or(false)
    }
}

/// A poisoned lock means another thread panicked mid-update; recover rather
/// than wedging every presence read behind a dead tracker, the same choice
/// [`crate::ratelimit::RateLimiter`] makes.
fn lock(state: &Mutex<HashMap<UserId, Entry>>) -> MutexGuard<'_, HashMap<UserId, Entry>> {
    match state.lock() {
        Ok(guard) => guard,
        Err(poisoned) => poisoned.into_inner(),
    }
}

#[cfg(test)]
mod tests;
