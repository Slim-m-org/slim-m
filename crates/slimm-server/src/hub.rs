// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The in-process fan-out hub.
//!
//! Durable writes happen over REST; this hub carries the resulting events to
//! every connected WebSocket. It is two broadcast channels, one per event
//! class rather than one per scope: publishers (the REST handlers, and a few
//! WebSocket-originated signals) send an [`Event`], [`Hub::publish`] routes it
//! to the durable or the ephemeral channel by [`is_ephemeral`], and each
//! connection subscribes to both and filters events down to what its user is
//! allowed to see. Two class-based channels is ample for the small
//! self-hosted deployments this targets, and a per-scope router can replace
//! either half later without changing the publish side.
//!
//! Delivery order across concurrent writers is best-effort: two racing sends to
//! the same channel may fan out in either order, and the two channels carry no
//! ordering relative to each other at all. Clients apply durable events
//! strictly by their per-scope `seq`, so a brief out-of-order arrival is
//! reconciled on the client and never surfaces as reordering; ephemeral events
//! carry no `seq` and no ordering guarantee to begin with.
//!
//! A durable subscriber that falls too far behind is dropped by its channel (a
//! `Lagged` receive); the connection treats that as backpressure and closes,
//! and the client resyncs over REST. An ephemeral subscriber that falls behind
//! is *not* treated as backpressure: the connection skips forward and keeps
//! running, because losing a stale cursor position or stroke preview is
//! strictly better than forcing a full resync over it. Nothing here blocks a
//! publisher on either channel.
//!
//! The hub also hands out connection slots, capping how many WebSockets can be
//! open at once so a connection flood cannot exhaust the process, and gates
//! the same admission on memory headroom; see the `memory_guard` submodule's
//! own doc comment.

use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use tokio::sync::{OwnedSemaphorePermit, Semaphore, broadcast};

use crate::command_suggestions::Suggestions;
use crate::ephemeral::EphemeralBudget;
use crate::form_files::FormFiles;
use crate::presence::PresenceTracker;
use crate::presence::canvas_viewers::CanvasViewers;
use crate::presence::held_cursors::HeldCursors;
use crate::private_messages::PrivateMessages;
use crate::sleep::parking::{Order, Sleep};
use crate::typing::TypingTracker;

mod channel_news;
mod created_lookups;
mod event;
mod event_class;
mod event_util;
mod handshake;
mod listening_bots;
mod member_news;
mod memory_guard;
mod moderation_seq;
mod paced_news;
mod renumbering;
mod screen_annotation;
mod screen_consent;
mod voice_nudge;
pub use created_lookups::{CreatedFacts, CreatedLookups};
pub use event::{
    AccountNotificationScope, CallCardNews, CallKeyNews, CanvasEvent, CardChange, CommentChange,
    ConnectorRunRequest, Event, KeyNotice, MessageEvent, ModuleRoomChange, PresenceChange,
    RingDecline, RoleChange, RoleLook, RoomJson, SealedFor, SpokenAct, SpokenCandidate,
    SpokenConfirm, VoiceRemovalReason, WatchTickNews,
};
use event_class::{is_ephemeral, sender_of};
pub(crate) use event_class::{moves_permissions, moves_places};
pub use event_util::{CastBallot, ReactionChange, ReactionMoved};
pub use handshake::{PendingGuard, UserSocketGuard};
pub(crate) use listening_bots::AWAY;
pub use listening_bots::{Listening, ListeningBots};
pub(crate) use member_news::news_about;
use memory_guard::MemoryGuard;
pub use memory_guard::{MemoryAdmissionSnapshot, MemoryReading, RESERVE_BYTES, memory_limit_bytes};
use moderation_seq::{ModerationClock, is_moderation};
pub use renumbering::{Outdated, Renumbered};
pub use screen_annotation::{ScreenAnnotationEvent, ScreenAnnotationKind, Stamp, StampContent};
pub use screen_consent::ScreenConsent;

/// How many events the durable channel buffers per subscriber before the
/// slowest one starts losing the oldest and receives a `Lagged` error.
/// Referenced from [`Event`]'s own doc comments, in `hub/event.rs`, as the
/// bound a canvas frame is sized against.
pub(crate) const CHANNEL_CAPACITY: usize = 1024;

/// Backlog a bulk publisher lets a subscriber carry before it pauses.
const PUBLISH_BACKLOG_LIMIT: usize = CHANNEL_CAPACITY / 4;
/// How long one wait for the slowest subscriber may last before publishing resumes.
const PUBLISH_BACKLOG_MAX_WAIT: Duration = Duration::from_secs(2);
const PUBLISH_BACKLOG_POLL: Duration = Duration::from_millis(5);

/// How many events the ephemeral channel buffers before the slowest
/// subscriber starts losing the oldest.
///
/// Sized against the busiest classes it carries, all rate-limited (see
/// `crate::ratelimit::Class`): per drawer a cursor sustains 15/sec, an object
/// preview 15/sec, and a stroke preview is byte-metered but flushed about 20
/// times a second, so one drawer is up to roughly 50 events/sec. Four drawers
/// seen by a backgrounded phone is 200/sec; 4096 gives that about 20 seconds
/// before the oldest frame is dropped, and a stale cursor costs nothing.
///
/// A tokio broadcast channel keeps one shared ring of slots, not one per
/// subscriber, so memory is this many `Event`-sized slots in total, and the
/// point lists inside are `Arc`-shared.
pub(crate) const EPHEMERAL_CHANNEL_CAPACITY: usize = 4096;

/// Ceiling on simultaneously open WebSocket connections.
pub const MAX_CONNECTIONS: usize = 1024;

/// A cloneable handle to the broadcast channel and the connection limiter,
/// shared through app state.
///
/// Presence and typing are ephemeral, in-memory-only state (see
/// `crate::presence` and `crate::typing`), and both need to be visible to
/// every connection the way the broadcast channel already is, so they live
/// here rather than as their own `AppState` fields.
#[derive(Clone)]
pub struct Hub {
    sender: broadcast::Sender<Event>,
    ephemeral_sender: broadcast::Sender<Event>,
    slots: Arc<Semaphore>,
    max_connections: usize,
    presence: PresenceTracker,
    typing: TypingTracker,
    canvas_viewers: CanvasViewers,
    held_cursors: HeldCursors,
    ephemeral_budget: EphemeralBudget,
    private_messages: PrivateMessages,
    form_files: FormFiles,
    suggestions: Suggestions,
    listening_bots: ListeningBots,
    read_only: Arc<AtomicBool>,
    renumbering: renumbering::Renumbering,
    channel_news: channel_news::ChannelNews,
    paced_news: paced_news::PacedNews,
    permissions_epoch: Arc<AtomicU64>,
    places_epoch: Arc<AtomicU64>,
    blocks_epoch: Arc<AtomicU64>,
    idle_poll_interval: Duration,
    memory_guard: Arc<MemoryGuard>,
    moderation: Arc<ModerationClock>,
    /// Durable events since the start, counted before each goes to the sockets.
    published: Arc<AtomicU64>,
    /// The same, counted after.
    sent: Arc<AtomicU64>,
    handshake: handshake::Handshake,
    screen_consent: ScreenConsent,
    voice_nudges: voice_nudge::VoiceNudges,
}

/// Default value of [`Hub::idle_poll_interval`]: how often a live connection
/// checks whether its user just crossed the idle threshold, in either
/// direction, so the transition can be announced (see
/// `http::ws::signals::watch_idle`). Idle itself does not move this fast; it
/// only bounds how long an announcement can lag the real transition by.
const IDLE_POLL_INTERVAL: Duration = Duration::from_secs(30);

impl Default for Hub {
    fn default() -> Self {
        Self::new()
    }
}

impl Hub {
    pub fn new() -> Self {
        let (sender, _receiver) = broadcast::channel(CHANNEL_CAPACITY);
        let (ephemeral_sender, _ephemeral_receiver) =
            broadcast::channel(EPHEMERAL_CHANNEL_CAPACITY);
        Self {
            sender,
            ephemeral_sender,
            slots: Arc::new(Semaphore::new(MAX_CONNECTIONS)),
            max_connections: MAX_CONNECTIONS,
            presence: PresenceTracker::new(),
            typing: TypingTracker::new(),
            canvas_viewers: CanvasViewers::default(),
            held_cursors: HeldCursors::default(),
            ephemeral_budget: EphemeralBudget::default(),
            private_messages: PrivateMessages::default(),
            form_files: FormFiles::default(),
            suggestions: Suggestions::default(),
            listening_bots: ListeningBots::default(),
            read_only: Arc::default(),
            renumbering: renumbering::Renumbering::default(),
            channel_news: channel_news::ChannelNews::default(),
            paced_news: paced_news::PacedNews::default(),
            permissions_epoch: Arc::new(AtomicU64::new(0)),
            places_epoch: Arc::new(AtomicU64::new(0)),
            blocks_epoch: Arc::new(AtomicU64::new(0)),
            idle_poll_interval: IDLE_POLL_INTERVAL,
            memory_guard: Arc::new(MemoryGuard::new()),
            moderation: Arc::new(ModerationClock::new()),
            published: Arc::new(AtomicU64::new(0)),
            sent: Arc::new(AtomicU64::new(0)),
            handshake: handshake::Handshake::new(),
            screen_consent: ScreenConsent::default(),
            voice_nudges: voice_nudge::VoiceNudges::default(),
        }
    }

    /// Builds a hub with a small connection ceiling, so a test can reach it with a few sockets.
    pub fn with_connection_limit(limit: usize) -> Self {
        Self {
            slots: Arc::new(Semaphore::new(limit)),
            max_connections: limit,
            ..Self::new()
        }
    }

    /// Builds a hub whose memory guard reads a caller-controlled reading
    /// instead of the real cgroup files, so a test can flip the guard from
    /// admitting to refusing without restarting anything or touching the
    /// real filesystem. See `tests/it_infra/memory_admission.rs`.
    pub fn with_memory_reading(shared: Arc<Mutex<MemoryReading>>) -> Self {
        Self {
            memory_guard: Arc::new(MemoryGuard::with_shared_reading(shared)),
            ..Self::new()
        }
    }

    /// Builds a hub with a non-default typing TTL, so a test can wait out the
    /// self-expiry in milliseconds instead of the production few seconds.
    ///
    /// Delegates rather than repeating the body, the way `TypingTracker`'s own
    /// pair already does: a field added to one and not the other is the whole
    /// failure mode of a duplicated constructor, and this hub has grown a
    /// field since the copy was made.
    pub fn with_typing_ttl(ttl: Duration) -> Self {
        Self {
            typing: TypingTracker::with_ttl(ttl),
            ..Self::new()
        }
    }

    /// Builds a hub with a non-default idle poll interval, so a test can
    /// observe an idle transition being announced in milliseconds instead of
    /// the production 30 seconds, without needing 10 real minutes to pass to
    /// reach the idle threshold itself (see `presence::PresenceTracker`'s own
    /// `_at` methods for how a test drives that half instead).
    pub fn with_idle_poll_interval(interval: Duration) -> Self {
        Self {
            idle_poll_interval: interval,
            ..Self::new()
        }
    }

    /// How often a live connection checks whether its user just crossed the
    /// idle threshold; see [`Self::with_idle_poll_interval`].
    pub fn idle_poll_interval(&self) -> Duration {
        self.idle_poll_interval
    }

    /// Publishes an event to every current subscriber, on the durable or the
    /// ephemeral channel according to [`is_ephemeral`]. Does nothing if there
    /// are no subscribers on that channel; never blocks or errors from the
    /// caller's point of view.
    pub fn publish(&self, event: Event) {
        self.publish_with(event, true);
    }

    /// Publishes like [`Self::publish`] but leaves the permissions epoch alone, for an
    /// update the caller knows moves nobody's permissions.
    pub fn publish_keeping_permissions(&self, event: Event) {
        self.publish_with(event, false);
    }

    fn publish_with(&self, event: Event, may_move_permissions: bool) {
        let event = if is_moderation(&event) {
            Event::Stamped {
                seq: self.moderation.advance(),
                event: Box::new(event),
            }
        } else {
            event
        };
        // Bumped before the send, so no subscriber can act on a stale answer.
        match may_move_permissions {
            true => self.outdate_answers(&event),
            false => self.outdate_places(&event),
        }
        let sender = sender_of(&event);
        if is_ephemeral(&event) {
            let _ = self.ephemeral_sender.send(event);
        } else {
            // Counted first: a socket that subscribed in between reads one too many, never one too few.
            self.published.fetch_add(1, Ordering::AcqRel);
            let _ = self.sender.send(event);
            self.sent.fetch_add(1, Ordering::AcqRel);
        }
        if let Some((channel_id, user_id)) = sender
            && self.typing.stop(channel_id, user_id)
        {
            self.publish(Event::TypingStopped {
                channel_id,
                user_id,
            });
        }
    }

    /// Durable events since the start; read after subscribing, 0 means that none was missed.
    pub fn published(&self) -> u64 {
        self.published.load(Ordering::Acquire)
    }

    /// Tells every socket the front door keeps to leave, behind all events so far and with their
    /// number: one that comes later is missing in it, and the next server notices.
    pub(crate) fn order_to_park(&self, sleep: Sleep) {
        let heard = self.sent.load(Ordering::Acquire);
        let _ = self.sender.send(Event::Park(Order { sleep, heard }));
    }

    /// Events the slowest durable subscriber has not yet taken off the channel.
    pub fn durable_backlog(&self) -> usize {
        self.sender.len()
    }

    /// Whether a durable subscriber is carrying enough backlog that a bulk publisher should pause.
    pub fn publish_backlogged(&self) -> bool {
        self.durable_backlog() >= PUBLISH_BACKLOG_LIMIT
    }

    /// Pauses a bulk publisher while a subscriber is far behind, so a big burst cannot push one
    /// past [`CHANNEL_CAPACITY`] and force it to resync. Returns false when the wait timed out,
    /// meaning a subscriber has stalled.
    pub async fn wait_for_publish_headroom(&self) -> bool {
        if self.durable_backlog() < PUBLISH_BACKLOG_LIMIT {
            tokio::task::yield_now().await;
            return true;
        }
        let deadline = tokio::time::Instant::now() + PUBLISH_BACKLOG_MAX_WAIT;
        while self.durable_backlog() >= PUBLISH_BACKLOG_LIMIT
            && tokio::time::Instant::now() < deadline
        {
            tokio::time::sleep(PUBLISH_BACKLOG_POLL).await;
        }
        self.durable_backlog() < PUBLISH_BACKLOG_LIMIT
    }

    /// Connections and consumers currently subscribed to the durable channel.
    pub fn durable_subscribers(&self) -> usize {
        self.sender.receiver_count()
    }

    /// The number of the latest moderation event, for the connect `hello`; see
    /// `hub::moderation_seq`.
    pub fn moderation_head(&self) -> u64 {
        self.moderation.head()
    }

    /// Goes on from the head of a server that fell asleep; only before the first socket.
    pub(crate) fn go_on_from_moderation_head(&self, head: u64) {
        self.moderation.go_on_from(head);
    }

    /// A counter bumped whenever a published event means permissions moved.
    ///
    /// This exists so a cached permission answer can be invalidated by the
    /// *write*, not by the reader's place in the event stream. Delivery order
    /// across concurrent writers is best-effort (see this module's own note),
    /// so a connection can receive a `message.created` published by one
    /// request before the `overwrite.changed` published by another that
    /// already committed. A cache keyed on events alone would serve the
    /// pre-revocation answer for that message. Bumping a shared counter inside
    /// `publish`, before the send, makes the invalidation immediate and global
    /// instead, and leaves only the gap between a handler's commit and its
    /// publish call - which carries no await in any handler that publishes one
    /// of these, or bumps it before the wait ([`Self::outdate_answers`]).
    pub fn permissions_epoch(&self) -> u64 {
        self.permissions_epoch.load(Ordering::Acquire)
    }

    /// Like [`Self::permissions_epoch`], for a cached list of channels, categories and their
    /// overwrites.
    pub(crate) fn places_epoch(&self) -> u64 {
        self.places_epoch.load(Ordering::Acquire)
    }

    /// Moves whenever anyone's block list changes, so a connection's cached
    /// block list is read again; see `http::ws::permission_cache`.
    pub fn blocks_epoch(&self) -> u64 {
        self.blocks_epoch.load(Ordering::Acquire)
    }

    /// Called by the block and unblock handlers once the change has committed.
    /// A block also rewrites the DM grant, so cached permissions go stale with it.
    pub fn blocks_changed(&self) {
        self.blocks_epoch.fetch_add(1, Ordering::Release);
        self.permissions_epoch.fetch_add(1, Ordering::Release);
    }

    /// Subscribes a new connection to the durable event stream: messages,
    /// channel/role/presence changes, and durable canvas state. A subscriber
    /// that falls behind on this channel is expected to resync; see
    /// [`Self::subscribe_ephemeral`] for the channel where that is not true.
    pub fn subscribe(&self) -> broadcast::Receiver<Event> {
        self.sender.subscribe()
    }

    /// Subscribes a new connection to the ephemeral event stream: live canvas
    /// cursor and stroke-preview frames. A subscriber that falls behind here
    /// must skip forward and keep running rather than resync - see this
    /// module's own doc comment.
    pub fn subscribe_ephemeral(&self) -> broadcast::Receiver<Event> {
        self.ephemeral_sender.subscribe()
    }

    /// Claims a connection slot, or `None` if the ceiling is reached. The permit
    /// is held for the connection's lifetime and releases the slot when dropped.
    pub fn try_connect(&self) -> Option<OwnedSemaphorePermit> {
        self.slots.clone().try_acquire_owned().ok()
    }

    /// How many WebSocket connections are open right now, for `/metrics`.
    /// Derived from the semaphore's own remaining permits rather than a
    /// second counter, so it cannot drift from what actually gates a connect.
    pub fn connection_count(&self) -> usize {
        self.max_connections - self.slots.available_permits()
    }

    /// Whether the memory guard admits a new connection right now; see
    /// `hub::memory_guard`'s own doc comment. Only gates admission - never
    /// disturbs a connection already open.
    pub fn admit_memory(&self) -> bool {
        self.memory_guard.admit()
    }

    /// The memory guard's own view of the ceiling, current usage, and
    /// refusal count, for `/metrics`.
    pub fn memory_admission_snapshot(&self) -> MemoryAdmissionSnapshot {
        self.memory_guard.snapshot()
    }

    /// The shared, cloneable presence tracker (a cheap `Arc` clone).
    pub fn presence(&self) -> PresenceTracker {
        self.presence.clone()
    }

    /// Each sharer's last relayed drawing consent, which the stamp route checks.
    pub fn screen_consent(&self) -> &ScreenConsent {
        &self.screen_consent
    }

    /// Who has a board open, for the viewer roster (a cheap `Arc` clone).
    pub fn canvas_viewers(&self) -> CanvasViewers {
        self.canvas_viewers.clone()
    }

    /// Cursors held for clients with no socket (a cheap `Arc` clone).
    pub fn held_cursors(&self) -> HeldCursors {
        self.held_cursors.clone()
    }

    /// The shared, cloneable typing tracker (a cheap `Arc` clone).
    pub fn typing(&self) -> TypingTracker {
        self.typing.clone()
    }

    /// How many private messages each bot has spent per anchor.
    pub fn ephemeral_budget(&self) -> EphemeralBudget {
        self.ephemeral_budget.clone()
    }

    /// Private messages whose buttons can still be pressed.
    pub fn private_messages(&self) -> PrivateMessages {
        self.private_messages.clone()
    }

    /// What people gave bots in forms, for as long as those may fetch it.
    pub fn form_files(&self) -> FormFiles {
        self.form_files.clone()
    }

    /// Autocomplete questions waiting for a bot.
    pub(crate) fn suggestions(&self) -> Suggestions {
        self.suggestions.clone()
    }

    /// Set once at startup by `SLIMM_READ_ONLY`; [`crate::http::read_only`] does the refusing.
    pub fn set_read_only(&self) {
        self.read_only.store(true, Ordering::Relaxed);
    }

    pub fn is_read_only(&self) -> bool {
        self.read_only.load(Ordering::Relaxed)
    }

    /// The bots a command can reach, each for as long as it has a session that hears of one.
    pub fn listening_bots(&self) -> &ListeningBots {
        &self.listening_bots
    }
}

#[cfg(test)]
mod epoch_tests;

#[cfg(test)]
mod connection_count_tests;

#[cfg(test)]
mod parking_tests;

#[cfg(test)]
mod event_size_tests;

#[cfg(test)]
mod headroom_tests {
    use super::*;
    use crate::ids::{ChannelId, MessageId};

    fn deleted(channel_id: ChannelId) -> Event {
        Event::Message(MessageEvent::Deleted {
            channel_id,
            message_id: MessageId::generate(),
            op_seq: None,
            batch: None,
        })
    }

    async fn slow_subscriber_lagged(paced: bool) -> bool {
        let hub = Hub::new();
        let mut rx = hub.subscribe();
        let reader = tokio::spawn(async move {
            loop {
                match rx.recv().await {
                    Err(broadcast::error::RecvError::Lagged(_)) => return true,
                    Err(_) => return false,
                    Ok(_) => tokio::time::sleep(Duration::from_millis(1)).await,
                }
            }
        });
        let channel = ChannelId::generate();
        for _ in 0..2_500 {
            if paced {
                hub.wait_for_publish_headroom().await;
            }
            hub.publish(deleted(channel));
        }
        drop(hub);
        reader.await.unwrap()
    }

    #[tokio::test]
    async fn a_burst_overruns_a_slow_subscriber_without_pacing() {
        assert!(slow_subscriber_lagged(false).await);
    }

    #[tokio::test]
    async fn pacing_keeps_a_slow_subscriber_inside_the_channel() {
        assert!(!slow_subscriber_lagged(true).await);
    }
}
