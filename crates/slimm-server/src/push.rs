// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Push notification triggering: turns a new message into (at most) one wake
//! per idle recipient, without ever slowing down or failing the send that
//! triggered it.
//!
//! What that wake carries is [`envelope`]'s subject, and the short version is
//! that the relay can read none of it either way: a device that asked for
//! message content gets a preview sealed to its own key, and every other
//! device gets the same content-free envelope it always did.
//!
//! [`PushSender`] without a relay is a supported deployment and a quiet no-op, never an error: a
//! LAN-only self-host has nowhere for a relay to reach it. With `SLIMM_PUSH_RELAY_URL` alone the
//! server gets its own key ([`registration`]), and `SLIMM_PUSH_RELAY_KEY` always wins over that
//! one. The URL's scheme is checked once at startup (`crate::sidecar_url::validate`): `http://`
//! leaks every recipient's push token and the relay bearer key in cleartext, so it is refused
//! unless the relay is loopback or private-range.
//!
//! Triggering reads the client-reported lifecycle state, never raw WebSocket
//! presence: iOS suspends a socket without closing it, so a live connection is
//! not proof the app can show anything. A short debounce, keyed per
//! `(channel, recipient)` and evaluated only after lifecycle filtering,
//! collapses a burst of messages to one recipient into one wake instead of one
//! push per message, without one recipient's suppressed window ever silencing
//! a different recipient. A window that turns out to have delivered nobody
//! anything (a relay error, or a stored key too corrupt to seal to) is
//! released rather than left spent, so it collapses a burst instead of
//! dropping the next message's wake outright; see [`Debounce`].
//!
//! [`PushSender::notify_message`] is called synchronously from the message
//! send handler but does no I/O itself: it makes a cheap in-memory decision
//! (is push even enabled?) and, if so, hands everything else, including the
//! debounce, to a detached [`tokio::spawn`]ed task. The message is already
//! committed and its response already on the way back to the caller, so
//! nothing here can turn a successful send into an error, and nothing here can
//! make it slower.
//!
//! What outlives the process is a small row, stored with the message itself and removed once
//! the relay has answered; [`outbox`] sends from it what a stop or an unreachable relay left.

mod admin_alert;
mod attention;
mod call_end;
mod call_ring;
mod channel_label;
mod channel_names;
mod compose;
mod debounce;
mod deliver;
mod dispatch;
mod envelope;
mod mention_grammar;
mod new_contacts;
pub mod outbox;
mod preview_text;
mod read_clear;
// pub(crate): crate::mentions reuses resolved_mentions directly rather than reimplementing it.
pub(crate) mod recipients;
pub mod registration;
mod relay;
mod relay_key;
mod resend;
mod sealing;
mod security;
mod send_id;
mod spoiler_mask;
mod voice_notice;

use std::collections::{HashMap, HashSet};
use std::sync::atomic::{AtomicI64, AtomicU32, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use crate::config::Config;
use crate::ids::{CallRingId, ChannelId, DeviceId, MessageId, Seq, UserId};
use crate::presence::PresenceTracker;
use crate::sleep::work;
use crate::store::{Store, Wake};

use debounce::Debounce;

pub use admin_alert::AdminAlertPush;
pub use attention::{SkipReason, narrow_for_attention, skip_reasons};
pub(crate) use channel_names::ChannelNames;
pub use recipients::{message_recipients, message_recipients_limited_to};
use relay_key::RelayKey;
pub use relay_key::RelayStanding;
pub use security::NewDeviceSignIn;
pub use voice_notice::VoiceNotice;

/// How long a burst of messages in one channel collapses into a single wake.
/// Leading-edge: the first message in a burst fires immediately and the rest
/// are suppressed until the window elapses, rather than waiting out a
/// trailing quiet period before anyone is notified.
const DEFAULT_DEBOUNCE_WINDOW_MS: i64 = 10_000;

/// Triggers push for new messages. Cheap to clone (an `Option<Arc<_>>` plus an
/// `Arc<Debounce>`), so it lives directly on [`crate::http::AppState`].
#[derive(Clone)]
pub struct PushSender {
    inner: Option<Arc<Enabled>>,
    debounce: Arc<Debounce>,
    read_clear: Arc<read_clear::ReadClearGate>,
    outbox: Arc<outbox::Outbox>,
    new_contacts: Arc<new_contacts::NewContacts>,
    registration_pause: Duration,
}

struct Enabled {
    http: reqwest::Client,
    /// Without a slash at the end, so one relay has one key however it is written.
    relay_url: String,
    send_url: String,
    key: RelayKey,
    /// Messages the relay refused as `forbidden` since start, i.e. a device it will not
    /// deliver to for this server's key.
    forbidden: AtomicU64,
    /// Sends in a row that did not reach the relay at all; any answer resets it.
    relay_failures: AtomicU32,
    /// Until when (epoch ms) to send the kinds an older relay knows, after one refused the new ones.
    legacy_kinds_until: AtomicI64,
    /// Rings that ended recently, so a ring resend still waiting does not go out after its call.
    ended_rings: Mutex<HashMap<CallRingId, Instant>>,
}

impl Enabled {
    /// Redirects are refused; see [`PushSender::with_debounce_window_ms`].
    fn new(url: &str, key: RelayKey) -> Self {
        let http = reqwest::Client::builder()
            .timeout(relay::RELAY_TIMEOUT)
            .connect_timeout(relay::CONNECT_TIMEOUT)
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .expect("building the push relay HTTP client");
        let relay_url = url.trim_end_matches('/').to_owned();
        Self {
            http,
            send_url: format!("{relay_url}/v1/send"),
            relay_url,
            key,
            forbidden: AtomicU64::new(0),
            relay_failures: AtomicU32::new(0),
            legacy_kinds_until: AtomicI64::new(0),
            ended_rings: Mutex::new(HashMap::new()),
        }
    }

    fn mark_ring_ended(&self, ring_id: CallRingId) {
        let mut ended = self
            .ended_rings
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let now = Instant::now();
        ended.retain(|_, at| now.duration_since(*at) < ENDED_RING_MEMORY);
        ended.insert(ring_id, now);
    }

    fn ring_ended(&self, ring_id: CallRingId) -> bool {
        let ended = self
            .ended_rings
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        ended.contains_key(&ring_id)
    }
}

/// Longer than any ring resend can wait, so a mark outlives every send it must stop.
const ENDED_RING_MEMORY: Duration = Duration::from_secs(60);

impl PushSender {
    /// Members and channels no phone shows a notification for, which a sleep must not make it forget.
    pub(crate) fn kept(&self) -> Vec<(uuid::Uuid, uuid::Uuid)> {
        self.read_clear.kept()
    }

    pub(crate) fn put_back(&self, cleared: Vec<(uuid::Uuid, uuid::Uuid)>) {
        self.read_clear.put_back(cleared);
    }

    /// Builds a sender from the process config and logs once why push is off, if it is. Fails if a
    /// relay URL with a key is not safe to use (see [`crate::sidecar_url::validate`]), so a
    /// misconfigured deployment refuses to start rather than leaking the first time it sends.
    pub fn new(config: &Config) -> anyhow::Result<Self> {
        Self::with_debounce_window_ms(config, DEFAULT_DEBOUNCE_WINDOW_MS)
    }

    /// [`Self::new`] with an explicit debounce window, so tests can exercise
    /// collapsing (and its expiry) without waiting out the real window.
    ///
    /// Redirects are refused rather than followed. reqwest strips sensitive
    /// headers across a redirect only when the host or port changes, comparing
    /// neither the scheme, so an https to http downgrade back to the same host
    /// would carry the relay bearer key and every device push token in it. The
    /// relay is a known endpoint we configure, so it has no business
    /// redirecting.
    pub fn with_debounce_window_ms(config: &Config, window_ms: i64) -> anyhow::Result<Self> {
        let inner = match (&config.push_relay_url, &config.push_relay_key) {
            (Some(url), Some(key)) => {
                crate::sidecar_url::validate(url, "SLIMM_PUSH_RELAY_URL")?;
                Some(Arc::new(Enabled::new(url, RelayKey::given(key))))
            }
            (Some(url), None) => match crate::sidecar_url::validate(url, "SLIMM_PUSH_RELAY_URL") {
                Ok(()) => Some(Arc::new(Enabled::new(url, RelayKey::to_be_asked_for()))),
                // Such a server started before it could get a key, so it has to go on starting.
                Err(err) => {
                    tracing::error!(error = %err, "push notifications are off");
                    None
                }
            },
            (None, Some(_)) => {
                tracing::warn!(
                    "SLIMM_PUSH_RELAY_KEY is set without SLIMM_PUSH_RELAY_URL; push notifications are off"
                );
                None
            }
            (None, None) => {
                tracing::info!("SLIMM_PUSH_RELAY_URL is not set; push notifications are off");
                None
            }
        };
        Ok(Self {
            inner,
            debounce: Arc::new(Debounce::new(window_ms)),
            read_clear: Arc::new(read_clear::ReadClearGate::new(read_clear::DEFAULT_WINDOW)),
            outbox: Arc::default(),
            new_contacts: Arc::new(new_contacts::NewContacts::new(new_contacts::DEFAULT_WINDOW)),
            registration_pause: registration::FIRST_PAUSE,
        })
    }

    /// [`Self::new`] with an explicit window for collapsing reads, so tests need not wait it out.
    pub fn with_read_clear_window(mut self, window: Duration) -> Self {
        self.read_clear = Arc::new(read_clear::ReadClearGate::new(window));
        self
    }

    /// [`Self::new`] with an explicit window for new conversations, so tests need not wait a minute.
    pub fn with_new_contact_window(mut self, window: Duration) -> Self {
        self.new_contacts = Arc::new(new_contacts::NewContacts::new(window));
        self
    }

    /// A sender that never reaches a relay. Distinct from a misconfigured
    /// [`Self::new`] only in that it never logs: it is the explicit choice a
    /// caller (mainly tests) makes, not the outcome of missing config.
    pub fn disabled() -> Self {
        Self {
            inner: None,
            debounce: Arc::new(Debounce::new(DEFAULT_DEBOUNCE_WINDOW_MS)),
            read_clear: Arc::new(read_clear::ReadClearGate::new(read_clear::DEFAULT_WINDOW)),
            outbox: Arc::default(),
            new_contacts: Arc::new(new_contacts::NewContacts::new(new_contacts::DEFAULT_WINDOW)),
            registration_pause: registration::FIRST_PAUSE,
        }
    }

    /// How many messages the relay has refused as `forbidden` since start; always zero for a
    /// disabled sender.
    pub fn relay_forbidden_total(&self) -> u64 {
        self.inner
            .as_ref()
            .map_or(0, |enabled| enabled.forbidden.load(Ordering::Relaxed))
    }

    /// Sends in a row the relay never answered; zero for a disabled sender or a healthy relay.
    pub fn relay_consecutive_failures(&self) -> u32 {
        self.inner
            .as_ref()
            .map_or(0, |enabled| enabled.relay_failures.load(Ordering::Relaxed))
    }

    /// Whether pushes reach a relay that takes them.
    pub fn is_enabled(&self) -> bool {
        self.relay_standing() == RelayStanding::Ready
    }

    /// Nothing while there is no key. One the relay refused still counts: what is sent meanwhile
    /// waits in the [`outbox`] for its replacement.
    fn ready(&self) -> Option<Arc<Enabled>> {
        let enabled = self.inner.as_ref()?;
        enabled.key.current().map(|_| enabled.clone())
    }

    /// `wake` for a message saying `content` that will be pushed, to go into the message's own
    /// transaction; nothing while push is switched off.
    pub async fn owed(
        &self,
        wake: Wake,
        (channel_id, content): (ChannelId, &str),
        (store, presence): (&Store, &PresenceTracker),
    ) -> Option<Wake> {
        self.ready()?;
        if !recipients::says_here(content) {
            return Some(wake);
        }
        let connected = presence.connected_ids();
        let here = match store.viewers_among(channel_id, &connected).await {
            Ok(here) => here,
            Err(err) => {
                tracing::warn!(error = %err, "push: could not tell who @here is");
                Vec::new()
            }
        };
        Some(Wake {
            here: Some(here),
            ..wake
        })
    }

    /// Considers pushing a wake for a message that was just committed.
    ///
    /// Synchronous and cheap: a disabled sender returns immediately without
    /// touching the database or the network. Otherwise the recipient lookup,
    /// lifecycle gating, per-recipient debounce, sealing, and relay call all
    /// happen in a detached background task, so this never blocks or fails
    /// the caller. The debounce is not decided here: it needs to know who the
    /// recipients are first, so it is evaluated inside that task instead (see
    /// [`Debounce`]).
    ///
    /// A message stored with a [`Wake`] is pushed even when this process ends in between; see
    /// [`outbox`].
    pub fn notify_message(&self, store: Store, sent: SentMessage) {
        let Some(enabled) = self.ready() else {
            return;
        };
        let id = sent.message_id;
        if !self.outbox.begin(id) {
            return;
        }
        let outbox = self.outbox.clone();
        let gates = (
            self.debounce.clone(),
            self.read_clear.clone(),
            outbox.clone(),
            self.new_contacts.clone(),
        );
        work::spawn("pushes", async move {
            let first = deliver::Again::default();
            let delivery = deliver::deliver(enabled, gates, store.clone(), sent, first);
            let outcome = outbox::contained(delivery).await;
            outbox.finish(store, id, outcome).await;
        });
    }

    /// For the end of a stop; see [`outbox`]. The caller limits how long. The summaries
    /// still held go out now, since the messages in them count as being pushed.
    pub async fn finish_up(&self) {
        self.outbox.finish_up().await;
    }

    /// Considers pushing a wake for a DM call ring that was just started.
    ///
    /// The same synchronous-and-cheap shape [`Self::notify_message`] already
    /// has: a disabled sender returns immediately, and everything else -
    /// the preference check, the lookup, sealing, and the relay call - runs
    /// in a detached background task so this never blocks the `ring` route's
    /// own response. No debounce: see `call_ring`'s own module doc for why a
    /// ring never needs one.
    pub fn notify_call_ring(
        &self,
        store: Store,
        channel_id: ChannelId,
        ring_id: CallRingId,
        caller_id: UserId,
        callee_id: UserId,
    ) {
        let Some(enabled) = self.ready() else {
            return;
        };
        work::spawn(
            "pushes",
            call_ring::deliver(enabled, store, channel_id, ring_id, caller_id, callee_id),
        );
    }

    /// Tells `user_id`'s other devices that `channel_id` was read on `origin`, so they take its
    /// notifications down and fix their badge. Reads in a burst collapse into one push.
    pub fn notify_read(
        &self,
        store: Store,
        user_id: UserId,
        channel_id: ChannelId,
        origin: DeviceId,
    ) {
        let Some(enabled) = self.ready() else {
            return;
        };
        let key = (user_id, channel_id, origin);
        if !self.read_clear.open(key) {
            return;
        }
        work::spawn(
            "pushes",
            read_clear::deliver(enabled, self.read_clear.clone(), store, key),
        );
    }

    /// One of `user_id`'s devices said whether it is open, or closed its last socket, so a phone's badge may count channels no push named.
    pub fn phone_left_or_reported(&self, user_id: UserId) {
        self.read_clear.forget_user(user_id);
    }

    /// Tells the callee's devices a ring ended, whatever ended it, so none keeps ringing.
    pub fn notify_call_end(
        &self,
        store: Store,
        channel_id: ChannelId,
        ring_id: CallRingId,
        caller_id: UserId,
    ) {
        let Some(enabled) = self.ready() else {
            return;
        };
        enabled.mark_ring_ended(ring_id);
        work::spawn(
            "pushes",
            call_end::deliver(enabled, store, channel_id, ring_id, caller_id),
        );
    }

    /// [`Self::notify_call_end`] for one callee of a ring that goes on for the others.
    pub fn notify_ring_declined(
        &self,
        store: Store,
        channel_id: ChannelId,
        ring_id: CallRingId,
        callee_id: UserId,
    ) {
        let Some(enabled) = self.ready() else {
            return;
        };
        work::spawn(
            "pushes",
            call_end::tell(enabled, store, channel_id, ring_id, vec![callee_id]),
        );
    }

    /// Wakes the devices of members who asked to hear that a voice call started, grew or went live.
    /// Returns the members the relay delivered to.
    pub async fn notify_voice_activity(
        &self,
        store: Store,
        notice: VoiceNotice,
    ) -> HashSet<UserId> {
        let Some(enabled) = self.ready() else {
            return HashSet::new();
        };
        voice_notice::deliver(enabled, &self.read_clear, store, notice).await
    }

    /// Pushes an operator alert to `recipients`, who the caller has already checked and unmuted.
    pub fn notify_admin_alert(&self, store: Store, recipients: Vec<UserId>, alert: AdminAlertPush) {
        let Some(enabled) = self.ready() else {
            return;
        };
        work::spawn(
            "pushes",
            admin_alert::deliver(enabled, store, recipients, alert),
        );
    }

    /// Alerts an account's other devices that a device it has not used before signed in.
    pub fn notify_new_device_sign_in(&self, store: Store, sign_in: NewDeviceSignIn) {
        let Some(enabled) = self.ready() else {
            return;
        };
        work::spawn("pushes", security::deliver(enabled, store, sign_in));
    }
}

/// What [`PushSender::notify_message`] needs to know about a message that was
/// just committed, bundled rather than five positional arguments.
///
/// `content` is read to resolve `@`-mentions for [`message_recipients`]'s
/// thread narrowing, and, for a device that asked for it, to build the preview
/// sealed inside that device's own envelope. It is never put on the wire in a
/// form the relay can read: a preview only ever exists inside the sealed box,
/// which is why this is a per-device choice at all rather than a deployment
/// one. See [`envelope`]'s module docs.
#[derive(Clone)]
pub struct SentMessage {
    pub channel_id: ChannelId,
    pub author_id: UserId,
    pub message_id: MessageId,
    pub seq: Seq,
    pub content: String,
    pub presence: PresenceTracker,
    /// The replied-to author a reply chose to ping; pushed as a mention.
    pub reply_ping: Option<UserId>,
    /// Whose `MENTION_EVERYONE` decides how far `@everyone`, `@here` and role mentions reach.
    /// The author for what they wrote; `None` gives text they did not write no mass reach.
    pub mass_authority: Option<UserId>,
    /// When set, only these members are pushed as mentioned.
    pub mention_only: Option<Vec<UserId>>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn disabled_sender_reports_disabled() {
        assert!(!PushSender::disabled().is_enabled());
    }

    // The URL-scheme rules themselves (https always fine, http only for a
    // loopback/private host) are `sidecar_url`'s own tests; this file only
    // proves `PushSender` actually wires that check in below.

    #[test]
    fn with_debounce_window_ms_rejects_a_cleartext_public_relay() {
        let config = Config {
            port: 0,
            database_path: String::new(),
            hash_concurrency: 1,
            push_relay_url: Some("http://relay.example.com".to_owned()),
            push_relay_key: Some("key".to_owned()),
            ..Config::default()
        };
        assert!(
            PushSender::with_debounce_window_ms(&config, 1_000).is_err(),
            "a cleartext relay over the public internet must fail loudly at startup"
        );
    }
}
