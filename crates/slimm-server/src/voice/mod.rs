// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! LiveKit room access: minting the capability tokens a client joins with, and
//! evicting somebody who should no longer be in a room.
//!
//! [`VoiceService`] is a two-state thing rather than an error path, the same
//! shape as [`crate::push::PushSender`]. A text-only self-host is a supported
//! way to run this and should not have to stand up an SFU, so an unconfigured
//! deployment simply reports that voice is unavailable.
//!
//! Three things about the token matter more than the rest:
//!
//! - **The room name is derived here, never taken from the client.** It is a
//!   pure function of the channel id ([`room_for_channel`]), so asking for a
//!   token is asking for a specific channel and the permission check that
//!   follows is about that channel. A client-supplied room name would let
//!   somebody with voice rights in one channel mint a token for another.
//! - **The grants are derived from the permission bitfield**, not from a role
//!   name or a flag: `CONNECT` is what lets you in at all, `SPEAK` is what
//!   lets you publish, `USE_CANVAS` is what lets you send data. Someone with
//!   listen-only rights gets a token that cannot publish, so the SFU enforces
//!   it too rather than trusting the client to hide a button.
//! - **The TTL is short, but the SFU renews what it accepts.** A LiveKit token is a
//!   bearer credential the server cannot revoke once handed out, so a kicked participant is
//!   removed through the room service ([`VoiceService::remove_participant`]). The SFU gives every
//!   connection it accepts a renewed token, so a join with no mint in the last
//!   [`TOKEN_TTL_SECS`] is re-checked when its webhook arrives, and grants that change mid-call
//!   are pushed to the SFU ([`VoiceService::set_participant_grants`]).
//!
//! A kick or a timeout is a deliberate eviction; a terminated app is not, and
//! nothing tells this service about it directly, since a killed process runs
//! no code and the SFU's own reconnect grace period is not this project's to
//! set. [`VoiceService::sweep_stale_calls_at`] is what closes that: a live
//! client refreshes its own entry on an interval, and a refresh that stops
//! arriving is what the sweep, run from `lib.rs`, treats as gone unless the
//! SFU still reports the member's media active. See `voice::heartbeat` for
//! the bound this actually gives.

use serde::Serialize;

use crate::config::{BridgeSettings, Config, EncryptedCalls};
use crate::ids::{ChannelId, UserId};

mod afk;
mod asked_calls;
mod call_card;
mod call_record;
mod encrypted_calls;
pub(crate) mod encrypted_join;
mod heartbeat;
mod in_call;
pub(crate) mod join_rules;
mod live_state;
mod mint;
mod move_permits;
mod notice_windows;
mod open_calls;
mod raised_hands;
mod recent_joins;
mod ring;
mod room_admin;
mod room_lifecycle;
mod roster;
mod stale_calls;
mod take_out;
mod token;
mod watch_viewing;
mod webhook;
use crate::alarm::Alarm;
pub use afk::AfkTracker;
pub use asked_calls::{AskedCalls, Grants};
pub use call_card::{
    CARD_BYTES, CARD_ID_BYTES, CardBytes, CardFault, CardId, Expected, SEALED_KEY_BYTES, SealedKey,
    VERSION as CALL_CARD_VERSION, VOUCH_CONTEXT, card_id, check as check_card,
};
pub(crate) use call_record::{
    begin_answered_call, finish_answered_call, push_if_heard, record_finished_call,
};
pub use encrypted_calls::{
    CallKeys, EncryptedCallRegistry, GRACE as CALL_GRACE, KeyRefusal, MAX_PEOPLE, Mode,
    NormalBecause, Person, RunningCall, VouchedCard,
};
use heartbeat::{CallHeartbeats, IN_CALL_WITHIN};
pub use in_call::Listing;
pub use live_state::RoomLiveState;
pub use move_permits::MovePermits;
pub use notice_windows::{NOTICE_WINDOW_MS, NoticeWindows};
pub use open_calls::{OpenCall, OpenCalls};
use raised_hands::RaisedHands;
pub use recent_joins::RecentJoins;
pub use ring::{CallRingOutcome, CallRings, Canceled, Declined, RING_TIMEOUT, StaleRing};
pub use roster::{RoomParticipant, RosterCache};
pub(crate) use take_out::take_out;
use token::http_url_for;
pub use token::{HOLDER_ATTRIBUTE, VoiceDevice};
pub use webhook::{WebhookError, WebhookEvent, channel_for_room, is_screen_share_source};

/// How long a join token is good for.
///
/// Short on purpose: this is a bearer credential. Long enough to cover a slow join and a
/// reconnect, and also the window inside which a join counts as the one its mint was for.
const TOKEN_TTL_SECS: u64 = 120;

/// Enforced at compile time so raising the lifetime is a deliberate act.
const _: () = assert!(TOKEN_TTL_SECS <= 300);

/// How long the server's own room-admin token is good for. Only ever used for
/// one immediate call, so it needs no room to spare.
const ADMIN_TOKEN_TTL_SECS: u64 = 30;

/// A minted room credential, and everything the client needs to use it.
#[derive(Debug, Clone, Serialize)]
pub struct RoomToken {
    /// The SFU to connect to.
    pub url: String,
    /// The room to join. Derived from the channel, echoed so the client does
    /// not have to know the derivation rule.
    pub room: String,
    pub token: String,
    /// Unix milliseconds, so a client can re-mint before it lapses rather
    /// than discovering the expiry by being disconnected.
    pub expires_at: i64,
    /// Whether this token allows publishing audio, so the UI can show a
    /// listen-only state up front instead of after the SFU refuses.
    pub can_publish: bool,
}

/// Why a token could not be minted.
#[derive(Debug)]
pub enum VoiceError {
    /// This deployment has no SFU configured, so it has no voice at all.
    Unavailable,
    Internal(anyhow::Error),
}

impl From<anyhow::Error> for VoiceError {
    fn from(err: anyhow::Error) -> Self {
        VoiceError::Internal(err)
    }
}

/// The room a channel's voice happens in.
///
/// A pure function of the channel id, so it is stable across restarts and
/// impossible for a client to influence.
pub fn room_for_channel(channel_id: ChannelId) -> String {
    format!("channel-{channel_id}")
}

/// The identity prefix of a call-audio listener; no user id ever starts with it.
pub const LISTENER_IDENTITY_PREFIX: &str = "listener-";

/// The identity prefix of a text-to-speech participant (decision 0142); no user id ever starts with it.
pub const SPEAKER_IDENTITY_PREFIX: &str = "tts-";

/// The participant attribute carrying a deafened listener, read by every client.
pub const DEAFENED_ATTRIBUTE: &str = "deafened";
const DEAFENED_ATTRIBUTE_ON: &str = "true";

/// The participant attribute carrying when a raised hand went up, in unix milliseconds.
pub const HAND_ATTRIBUTE: &str = "hand_raised_at";

/// An attribute no participant ever carries, cleared to make the SFU announce someone at once;
/// see [`VoiceService::announce_participant`].
pub const ANNOUNCE_ATTRIBUTE: &str = "announce";

/// The participant attribute carrying the [`VoiceService::device_tag`] a token was minted for,
/// so the roster can tell a member's own device apart.
pub const DEVICE_ATTRIBUTE: &str = "slimm.device";

/// Mints LiveKit room tokens and evicts participants.
#[derive(Clone)]
pub struct VoiceService {
    inner: Option<std::sync::Arc<Enabled>>,
    people_max: Option<u32>,
    /// Ephemeral, independent of `inner`: it costs nothing to keep even when
    /// no SFU is configured, and a `VoiceService::new` that later reloads a
    /// config with voice freshly enabled starts this bookkeeping empty either way.
    heartbeats: CallHeartbeats,
    /// Rung when the stale-call sweep gets something to look at.
    call_work: Alarm,
    /// Ephemeral, the same independence from `inner` [`Self::heartbeats`] has;
    /// see `voice::ring`'s own module doc.
    rings: CallRings,
    /// Ephemeral like its siblings above; see `voice::live_state`'s own doc.
    live_state: RoomLiveState,
    roster_cache: roster::RosterCache,
    /// Ephemeral like its siblings; see `voice::watch_viewing`'s own doc.
    watch_viewing: watch_viewing::WatchViewing,
    /// Ephemeral like its siblings; see `voice::notice_windows`'s own doc.
    notice_windows: NoticeWindows,
    /// Ephemeral like its siblings; see `voice::asked_calls`'s own doc.
    asked_calls: AskedCalls,
    move_permits: MovePermits,
    /// Ephemeral like its siblings; see `voice::afk`'s own doc.
    afk: AfkTracker,
    /// Ephemeral like its siblings; see `voice::recent_joins`'s own doc.
    recent_joins: RecentJoins,
    raised_hands: RaisedHands,
    /// Ephemeral like its siblings; see `voice::open_calls`'s own doc.
    open_calls: OpenCalls,
    /// What each running call is and who holds a card in it; see `voice::encrypted_calls`.
    encrypted_calls: EncryptedCallRegistry,
    /// Held across a whole re-check of who may stay, so each one sees the grants the last one pushed.
    access_pass: std::sync::Arc<tokio::sync::Mutex<()>>,
    /// The way in for Discord voice bots, when the operator set one up.
    bridge: Option<std::sync::Arc<BridgeSettings>>,
}

struct Enabled {
    url: String,
    api_key: String,
    api_secret: String,
    http: reqwest::Client,
    /// The room service base, derived from the client URL by swapping the
    /// WebSocket scheme for its HTTP equivalent. LiveKit serves both on the
    /// same host, and deriving it means one setting instead of two that can
    /// disagree.
    service_url: String,
}

impl VoiceService {
    /// The one place the ephemeral trackers are listed, so no constructor can differ from another.
    fn with_inner(inner: Option<std::sync::Arc<Enabled>>) -> Self {
        let call_work = Alarm::default();
        Self {
            inner,
            people_max: None,
            heartbeats: CallHeartbeats::ringing(call_work.clone()),
            rings: CallRings::new(),
            live_state: RoomLiveState::ringing(call_work.clone()),
            call_work,
            roster_cache: roster::RosterCache::default(),
            watch_viewing: watch_viewing::WatchViewing::default(),
            notice_windows: NoticeWindows::default(),
            asked_calls: AskedCalls::default(),
            move_permits: MovePermits::default(),
            afk: AfkTracker::default(),
            recent_joins: RecentJoins::default(),
            raised_hands: RaisedHands::default(),
            open_calls: OpenCalls::default(),
            encrypted_calls: EncryptedCallRegistry::default(),
            access_pass: std::sync::Arc::default(),
            bridge: None,
        }
    }

    /// Builds a service from config. Disabled unless the URL, key, and secret
    /// are all present, and logs which of the two it is once at startup.
    pub fn new(config: &Config) -> anyhow::Result<Self> {
        let inner = match config.livekit_settings()? {
            Some((url, key, secret)) => {
                let service_url = match config.livekit_service_url() {
                    Some(internal) => http_url_for(&internal)?,
                    None => http_url_for(&url)?,
                };
                tracing::info!(%url, %service_url, "voice enabled");
                Some(std::sync::Arc::new(Enabled {
                    url,
                    api_key: key,
                    api_secret: secret,
                    http: room_service_client(),
                    service_url,
                }))
            }
            None => {
                tracing::info!(
                    "SLIMM_LIVEKIT_URL / _API_KEY / _API_SECRET not all set; voice is disabled"
                );
                None
            }
        };
        Ok(Self::with_inner(inner)
            .with_bridge(config.voice_bridge_settings()?)
            .with_encrypted_calls(config.encrypted_calls)
            .with_people_max(config.call_people_max))
    }

    /// A service with no SFU behind it, for tests and text-only deployments.
    pub fn disabled() -> Self {
        Self::with_inner(None)
    }

    /// A service wired to an explicit key and secret, for tests that need to
    /// inspect a real signed token without standing up an SFU.
    pub fn for_test(url: &str, api_key: &str, api_secret: &str) -> Self {
        Self::with_inner(Some(std::sync::Arc::new(Enabled {
            url: url.to_owned(),
            api_key: api_key.to_owned(),
            api_secret: api_secret.to_owned(),
            http: room_service_client(),
            service_url: http_url_for(url).expect("test url"),
        })))
    }

    /// The same service, holding every call to at most `most` people.
    pub fn with_people_max(mut self, most: Option<u32>) -> Self {
        self.people_max = most.filter(|most| *most > 0);
        self
    }

    pub fn people_max(&self) -> Option<u32> {
        self.people_max
    }

    /// The same service with a bridge for Discord voice bots.
    pub fn with_bridge(mut self, bridge: Option<BridgeSettings>) -> Self {
        self.bridge = bridge.map(std::sync::Arc::new);
        self
    }

    /// The same service with encrypted calls switched on as far as `level` says.
    pub fn with_encrypted_calls(mut self, level: EncryptedCalls) -> Self {
        self.encrypted_calls = EncryptedCallRegistry::new(level);
        self
    }

    pub fn encrypted_calls(&self) -> &EncryptedCallRegistry {
        &self.encrypted_calls
    }

    pub fn bridge(&self) -> Option<&std::sync::Arc<BridgeSettings>> {
        self.bridge.as_ref()
    }

    /// The per-recipient limit on voice activity notices.
    pub fn notice_windows(&self) -> &NoticeWindows {
        &self.notice_windows
    }

    pub(crate) fn call_work(&self) -> &Alarm {
        &self.call_work
    }

    /// Whether the stale-call sweep has a heartbeat to age or a session to reopen.
    pub(crate) fn has_call_work(&self) -> bool {
        !self.heartbeats.is_empty()
            || self.live_state.has_deferred_reopens()
            || !self.encrypted_calls.is_empty()
    }

    /// The call each member last asked a token for.
    pub fn afk(&self) -> &AfkTracker {
        &self.afk
    }

    pub fn asked_calls(&self) -> &AskedCalls {
        &self.asked_calls
    }

    /// Who a bot moved into a call they may not connect to.
    pub fn move_permits(&self) -> &MovePermits {
        &self.move_permits
    }

    /// The answered DM call each channel has going.
    pub fn open_calls(&self) -> &OpenCalls {
        &self.open_calls
    }

    /// Waits for any running re-check of who may stay on a call, and keeps others out until dropped.
    pub async fn access_pass(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.access_pass.lock().await
    }

    /// When join tokens were last minted per channel.
    pub fn recent_joins(&self) -> &RecentJoins {
        &self.recent_joins
    }

    /// Who on each call plays the watch party's title themselves.
    pub fn watch_viewing(&self) -> &watch_viewing::WatchViewing {
        &self.watch_viewing
    }

    pub fn is_enabled(&self) -> bool {
        self.inner.is_some()
    }

    /// What everyone in `channel_id`'s room sees in place of `device_id`, which stays private.
    /// None when voice is off.
    pub fn device_tag(
        &self,
        channel_id: ChannelId,
        device: impl Into<VoiceDevice>,
    ) -> Option<String> {
        let enabled = self.inner.as_ref()?;
        Some(token::device_tag(
            &enabled.api_secret,
            channel_id,
            &device.into(),
        ))
    }

    #[cfg(test)]
    fn room_service_url(&self) -> Option<&str> {
        self.inner
            .as_deref()
            .map(|enabled| enabled.service_url.as_str())
    }

    /// Whether the configured SFU answers right now, for the `/metrics`
    /// reachability gauge - the check `compose-smoke` already runs by hand
    /// against the room service, made ongoing so an operator learns of a
    /// crashlooping LiveKit without a healthy-looking server hiding it.
    ///
    /// `None` when no SFU is configured, since there is nothing to ask.
    /// Otherwise a plain, unauthenticated HTTP round trip to the room
    /// service's own base address: any response at all, of any status,
    /// means the process behind it is up and answering, which is the
    /// question this asks - "is it there", not "was this request valid".
    /// Bounded by the same 5-second client timeout every other call to the
    /// room service already uses, so a hung SFU cannot stall a scrape
    /// indefinitely.
    pub async fn probe_reachable(&self) -> Option<bool> {
        let enabled = self.inner.as_ref()?;
        Some(enabled.http.get(&enabled.service_url).send().await.is_ok())
    }

    /// Records that `user_id` is still on `channel_id`'s call as of now,
    /// reporting whether this was the first heartbeat recorded for this
    /// `(user, channel)` pair - a real join rather than a routine refresh.
    /// `http::voice`'s handler uses this rather than a separate
    /// [`Self::has_heartbeat`] check followed by a plain record: two
    /// concurrent first heartbeats for the same pair could otherwise both
    /// observe "not present yet" across the gap between those two calls and
    /// both publish [`crate::hub::Event::VoiceActivityChanged`]. See
    /// [`CallHeartbeats`] for what refreshing this staves off.
    pub fn record_heartbeat_reporting_new(&self, user_id: UserId, channel_id: ChannelId) -> bool {
        self.raised_hands.seen(channel_id, user_id);
        self.heartbeats.record_reporting_new(user_id, channel_id)
    }

    /// Drops `user_id`'s heartbeat entry for `channel_id` outright,
    /// reporting whether there really was something to forget - the same
    /// single lock-held check-and-remove [`Self::record_heartbeat_reporting_new`]
    /// uses for a join, so two concurrent clean hangups for the same pair
    /// cannot both observe "still present" and both publish.
    ///
    /// Called when a client reports leaving a call cleanly: it has already
    /// disconnected from the SFU on its own, so there is nothing left for the
    /// sweep to usefully evict, only a wasted [`Self::remove_participant`]
    /// call and a misleading "removed a voice participant with no recent
    /// heartbeat" log line waiting to happen forty seconds later.
    pub fn forget_heartbeat_reporting_removed(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
    ) -> bool {
        let removed = self.say_goodbye(user_id, channel_id);
        self.take_back_card(channel_id, user_id);
        removed
    }

    /// [`Self::forget_heartbeat_reporting_removed`] for somebody who leaves by themselves. Their
    /// token stays good: a late goodbye may come after the one they or their other device took since.
    pub fn say_goodbye(&self, user_id: UserId, channel_id: ChannelId) -> bool {
        self.move_permits.end(user_id, channel_id);
        self.raised_hands.lower(channel_id, user_id);
        let removed = self
            .heartbeats
            .forget_reporting_removed(user_id, channel_id);
        self.give_up_card(channel_id, user_id);
        removed
    }

    /// Whether a heartbeat is on record for this `(user, channel)`. A test's
    /// tool for confirming a handler actually reached
    /// [`Self::record_heartbeat_reporting_new`] after the fact; a live
    /// caller deciding whether to publish a signal wants
    /// [`Self::record_heartbeat_reporting_new`] or
    /// [`Self::forget_heartbeat_reporting_removed`] instead, which answer
    /// the same question without the race a separate read-then-write opens.
    pub fn has_heartbeat(&self, user_id: UserId, channel_id: ChannelId) -> bool {
        self.heartbeats.contains(user_id, channel_id)
    }

    /// Who is beating on which call right now, from memory and without asking the SFU.
    pub fn beating(&self) -> Vec<(UserId, ChannelId)> {
        self.heartbeats
            .fresh_at(heartbeat::STALE_AFTER, std::time::Instant::now())
    }

    /// Every `(user, channel)` call with a heartbeat on record, for re-checking who may stay.
    pub fn calls(&self) -> Vec<(UserId, ChannelId)> {
        self.heartbeats.sessions()
    }

    /// Who is in `channel_id`'s call as of `now`, for deciding who to ring: a recent
    /// heartbeat, and no leave from the SFU since, so a dropped device is not counted.
    pub fn in_call_at(&self, channel_id: ChannelId, now: std::time::Instant) -> Vec<UserId> {
        self.heartbeats
            .fresh_in_at(channel_id, IN_CALL_WITHIN, now)
            .into_iter()
            .filter(|user| !self.live_state.has_left(channel_id, *user))
            .collect()
    }

    /// Whether `channel_id`'s call still has someone on it: a heartbeat not yet given up on, however
    /// late, and no leave from the SFU since.
    pub fn anyone_on_call(&self, channel_id: ChannelId) -> bool {
        self.heartbeats
            .sessions()
            .into_iter()
            .any(|(user, channel)| {
                channel == channel_id && !self.live_state.has_left(channel, user)
            })
    }

    /// [`Self::record_heartbeat_reporting_new`] with an explicit clock, so a test can put a
    /// heartbeat moments from staleness without a real sleep.
    pub fn record_heartbeat_at_for_test(
        &self,
        user_id: UserId,
        channel_id: ChannelId,
        now: std::time::Instant,
    ) {
        self.heartbeats.record_at(user_id, channel_id, now);
    }

    /// The shared, cloneable ring tracker (a cheap `Arc` clone), the same
    /// shape [`crate::hub::Hub::presence`] already uses to hand out shared
    /// ephemeral state: unlike [`Self::sweep_stale_calls_at`] and its
    /// heartbeat siblings above, a ring's own start/answer/decline/cancel/
    /// sweep methods live directly on [`CallRings`] rather than being
    /// mirrored here one by one, since every caller already reaches this
    /// through a `VoiceService` handle either way.
    pub fn rings(&self) -> CallRings {
        self.rings.clone()
    }
}

/// The room service client. Redirects are off: following one would carry the
/// admin bearer token to wherever the redirect points (issue 2088).
fn room_service_client() -> reqwest::Client {
    reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(5))
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .expect("building the livekit room service client")
}

#[cfg(test)]
mod room_service_tests;
#[cfg(test)]
mod tests;
