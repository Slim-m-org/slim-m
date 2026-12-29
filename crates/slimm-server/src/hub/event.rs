// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The [`Event`] enum: every fact `Hub::publish` can carry to a connection.
//!
//! Its doc comments are the closest thing this protocol has to a spec for what a live frame says.

use std::sync::Arc;

use crate::ephemeral::EphemeralMessage;
use crate::ids::{CallRingId, ChannelId, DeviceId, MessageId, RoleId, SessionId, UserId};
use crate::store::Channel;
use crate::voice::CallRingOutcome;

mod call_keys;
mod canvas;
mod connector_run;
mod message;
mod module_room;
mod notification_reason;
mod presence_change;
mod role_change;
mod spoken_confirm;

pub use call_keys::{CallCardNews, CallKeyNews, CardChange, KeyNotice, SealedFor};
pub use canvas::{CanvasEvent, CommentChange};
pub use connector_run::ConnectorRunRequest;
pub use message::MessageEvent;
pub use module_room::{ModuleRoomChange, RoomJson};
pub use notification_reason::{AccountNotificationScope, VoiceRemovalReason};
pub use presence_change::PresenceChange;
pub use role_change::{RoleChange, RoleLook};
pub use spoken_confirm::{SpokenAct, SpokenCandidate, SpokenConfirm};

/// Something that happened and should reach interested connections.
#[derive(Debug, Clone)]
pub enum Event {
    /// A canvas fact; see [`CanvasEvent`].
    Canvas(CanvasEvent),
    /// A message fact; see [`MessageEvent`].
    Message(MessageEvent),
    /// A session was revoked; any live connection on it must close at once.
    SessionRevoked(SessionId),
    /// Every session of an account but `kept` was revoked, including any revoked earlier.
    AccountSessionsRevoked {
        user_id: UserId,
        kept: Option<SessionId>,
    },
    /// A user's live connection count transitioned to or from zero, or their visibility preference
    /// changed while connected. Carries only the user id: each connection derives its own per-viewer
    /// status at delivery time (see `http::ws::authorize`), so a hidden user's true state is never
    /// present in the event payload, only in the answer computed for one specific viewer.
    PresenceChanged(PresenceChange),
    /// A member was timed out, or their timeout was lifted. `until` is Unix
    /// milliseconds, or `None` for a lift.
    ///
    /// Deployment-wide rather than channel-scoped, and carrying the deadline
    /// rather than only an id: unlike presence there is nothing per-viewer to
    /// derive, since the badge is the same fact for everyone who can see the
    /// member at all. Without this a timed-out member's composer stays
    /// enabled and their sends start failing with 403, which reads as the app
    /// being broken rather than as something a moderator did.
    MemberTimeoutChanged { user_id: UserId, until: Option<i64> },
    /// A moderator muted or deafened somebody in every call, or lifted it.
    VoiceSilenceChanged {
        user_id: UserId,
        muted: bool,
        deafened: bool,
    },
    /// A member accepted the rules, or (`None`) the join gate's settings
    /// changed. Either moves what a pending member may see, so every client
    /// re-asks what it is allowed to do; it carries no rules text.
    JoinGateChanged { user_id: Option<UserId> },
    /// A member was removed from the Space. Their own sockets close on the
    /// `SessionRevoked` events that accompany this; everyone else's member
    /// list uses this to drop them without waiting for a refetch. `deleted` marks an account
    /// deletion, which unlike a removal cannot be undone, so a bot may purge what it holds.
    MemberRemoved { user_id: UserId, deleted: bool },
    /// A removed member was let back in. The mirror of
    /// [`Event::MemberRemoved`], for the session that watched them vanish:
    /// without it a remove-then-restore leaves the member invisible in every
    /// already-open client until an unrelated refetch.
    MemberRestored(UserId),
    /// Somebody actually joined the Space: registration, an existing
    /// account spending an invite code (`Store::redeem_invite`), or somebody
    /// back from a kick. Not
    /// published for a restore from removal, which already has
    /// [`Event::MemberRestored`] and is not a new member.
    ///
    /// Carries only the id, the shape [`Event::MemberRemoved`] already uses:
    /// a receiving connection re-fetches the member from `GET /members` for
    /// anything more than that, the same reason a greeter bot resolves the
    /// rest of a profile over REST rather than this event carrying it.
    ///
    /// Does not move `hub::moves_permissions`: unlike a restore, a new
    /// member's arrival changes no other connection's already-cached answer
    /// for any channel it holds, since nobody was ever told "no" for this
    /// user first. An existing account spending a role invite gets
    /// [`Event::MemberRoleChanged`] beside it, which does move it.
    MemberJoined(UserId),
    /// Space ownership passed to this member, who now holds every permission. Carries only the
    /// id; their profile's `is_owner` travels on the `ProfileChanged` published beside it.
    OwnerChanged(UserId),
    /// A user changed their display name. Carries only the id, the shape
    /// [`Event::MemberRemoved`] already uses: the name itself lives in
    /// exactly one place, `users.display_name`, and a receiving connection
    /// re-asks `GET /users/{id}` rather than trusting a second copy riding
    /// the wire. This is what closes the debt recorded against
    /// `messages.author_display_name` - a message row already cached
    /// locally used to show whatever name was true when it arrived, forever;
    /// the client re-resolves a message's author against this event instead
    /// of trusting that stored copy for the rest of the session.
    ProfileChanged(UserId),
    /// A bot replaced its message menu entries or call controls. Carries only
    /// the bot, like [`Event::ProfileChanged`]: each client refetches the bot
    /// UI for the channels it has open, and that read applies the channel's
    /// own visibility, so nothing is masked per reader on the live path.
    BotUiChanged(UserId),
    /// A webhook of the channel was made, renamed, given a new address or revoked. Reaches only
    /// who holds `MANAGE_SERVER` and sees the channel, as the list of webhooks does.
    WebhooksChanged { channel_id: ChannelId },
    /// Someone started or refreshed typing in a channel.
    TypingStarted {
        channel_id: ChannelId,
        user_id: UserId,
    },
    /// A typing state ended, either by lapsing on its own without a refresh
    /// or an explicit end; the two are indistinguishable on the wire. See
    /// `crate::typing`.
    TypingStopped {
        channel_id: ChannelId,
        user_id: UserId,
    },
    /// A role was created, renamed, had its permission bits changed, or was
    /// deleted. Never carries the permission bits: those are gated behind
    /// MANAGE_ROLES over REST (`GET /roles`), and broadcasting them here would
    /// hand every member a privileged answer this event has no way to check
    /// them against. The name is not secret, members see it in the member
    /// list, and `change` adds the member-visible look
    /// (name, colour, hoist, mentionable) either side of the change when the
    /// publisher knows it. Deployment-wide like
    /// [`Event::MemberTimeoutChanged`] for the same reason: a role's bits feed
    /// every channel's evaluation at once, so there is no bounded per-channel
    /// audience to compute instead. A receiving client cannot resolve what
    /// changed, only that it should re-ask what it is now allowed to do.
    RoleChanged {
        role_id: RoleId,
        change: Option<Arc<RoleChange>>,
    },
    /// A role was granted to or revoked from a member. Carries both ids,
    /// which leaks nothing beyond `GET /members` already does for any caller:
    /// a member's held role ids are on their public profile. Broadcast rather
    /// than gated on the receiver for the same reason [`Event::MemberRemoved`]
    /// is: the fact itself is not privileged, only a role's bits are, and
    /// those never travel here either.
    MemberRoleChanged {
        user_id: UserId,
        role_id: RoleId,
        granted: bool,
        role_name: Option<String>,
    },
    /// A channel was created. Carries the full row, the way
    /// [`MessageEvent::Created`] carries its message: a fresh channel has no
    /// prior state to reconcile against, so whoever can view it right now is
    /// exactly who should be told, the same channel-scoped check every
    /// message event already uses. `Arc`-wrapped for the same reason.
    ///
    /// The `bool` is `restricted`: the same for every reader, so it rides
    /// the event once and delivery is still decided per subscriber.
    ChannelCreated(Arc<Channel>, bool),
    /// A channel was renamed, had its topic replaced, or moved in the
    /// deployment's order. Never changes what a channel's permission model
    /// allows, so the ordinary current-state channel-scoped check is exact
    /// here too: nobody's view of the channel changes, only its name, topic
    /// or position. `PUT /channels/order` publishes one of these per channel
    /// whose position actually moved, reusing this rather than a new variant.
    /// `Arc`-wrapped like [`Event::ChannelCreated`]: the two are matched
    /// together everywhere in `http::ws::authorization`, so only one of them
    /// staying a plain `Channel` would reintroduce the deep clone anyway.
    ChannelUpdated(Arc<Channel>, bool),
    /// A channel was soft-deleted. Carries only the id: there is nothing left
    /// to show once it is gone. Gated specially in `http::ws::authorize`
    /// rather than through the ordinary channel-scoped check, which would
    /// always answer "no such channel" the instant this fires and so would
    /// never reach anyone - see
    /// [`crate::store::Store::viewed_channel_before_delete`].
    ChannelDeleted { channel_id: ChannelId },
    /// A category was created, renamed, moved or deleted. Payload-free because it is broadcast
    /// unfiltered while `GET /categories` filters per viewer; clients re-fetch both lists.
    CategoryChanged,
    /// A deployment-wide Space display setting or the default theme changed; carries nothing, a client re-reads what it shows.
    SpaceSettingsChanged,
    /// A theme was published to or removed from the Space store; carries nothing, a client re-reads the store.
    SpaceThemesChanged,
    /// A custom emoji was added, renamed or removed. Every member sees the emoji, so this goes to
    /// all and names none. `in_space` is false for one that belongs to a bot, which other bots
    /// are not told of.
    EmojiChanged { in_space: bool },
    /// Copied people's names or authorship changed in bulk; a client reads profiles and history again.
    ImportedPeopleChanged,
    /// A channel permission overwrite was set or cleared for one role or one
    /// member. Carries only the channel id: the allow/deny mask is exactly
    /// the kind of privileged detail [`Event::RoleChanged`] withholds, and for
    /// the same reason. Gated by the ordinary current-state channel-scoped
    /// check, so a viewer who gains access is told immediately; a viewer
    /// whose access this change revokes is told through `previously_visible_to`,
    /// the pre-change snapshot [`Event::ChannelDeleted`] needed too.
    OverwriteChanged {
        channel_id: ChannelId,
        /// Who could view the channel immediately *before* this overwrite was
        /// written, among the members it affects.
        ///
        /// Carried because the ordinary per-viewer check answers the question
        /// one instant too late: a connection whose view this very change
        /// revoked now fails it, so gating on the current answer alone delivers
        /// to everyone except the people the change was about - and their rail
        /// keeps showing a channel they can no longer open, which is the whole
        /// symptom this event exists to fix.
        ///
        /// It leaks nothing. Every id in it is somebody who could see the
        /// channel a moment ago, and the frame carries only the channel id.
        /// Bounded by the deployment for an `@everyone` overwrite, by the role's
        /// membership for any other role, and by one for a member overwrite.
        /// Every subscriber scans it per event, so keep per-connection work off it.
        previously_visible_to: Arc<Vec<UserId>>,
    },
    /// Someone's presence on a channel's voice call changed: a first
    /// heartbeat for a `(user, channel)` pair (a join), a clean hangup's
    /// forgotten heartbeat, or the stale-heartbeat sweep evicting someone.
    /// Also published when someone on the call mutes or deafens, which the
    /// roster shows. Carries only the channel id, never who.
    ///
    /// This is a deliberate departure from [`MessageEvent::ThreadUpdated`], which
    /// carries its whole current answer: a thread's reply count is the same
    /// for every viewer, while a voice roster is not.
    /// `GET .../voice/roster` drops a participant whose
    /// `presence_visibility` is hidden from every viewer but themselves, and
    /// an id-only event is what keeps that guarantee structural rather than
    /// something a future edit to this event's payload could get wrong. A
    /// receiving connection re-fetches the roster, which already applies
    /// that per-viewer filtering, instead of being told who moved.
    VoiceActivityChanged { channel_id: ChannelId },
    /// A LiveKit webhook reported someone joined a channel's voice room.
    /// See `docs/decisions/0032-voice-participant-webhooks.md` for why this
    /// names the participant where `VoiceActivityChanged` deliberately does
    /// not: authorized per subscriber on the joiner's own presence
    /// visibility, the same guarantee the roster route already gives.
    VoiceParticipantJoined {
        channel_id: ChannelId,
        user_id: UserId,
    },
    /// The same webhook-sourced signal as [`Event::VoiceParticipantJoined`],
    /// for a participant leaving.
    VoiceParticipantLeft {
        channel_id: ChannelId,
        user_id: UserId,
    },
    /// The room's watch position, re-sampled by the bot running the watch
    /// party about every 5 seconds and on every play, pause or seek.
    ///
    /// Ephemeral by the reasons [`CanvasEvent::CursorMoved`] gives: no `seq`,
    /// never persisted, and a receiver that misses one is corrected by the
    /// next. The durable copy is `watch_sessions`, which a late joiner or a
    /// reconnect reads over REST. `ended` marks the bot's own end of the
    /// session; a bot that just stops ticking is over once the session's
    /// lifetime passes, so a receiver still treats silence as the end.
    /// `bot_user_id` and the epoch together name which session this belongs to.
    WatchTick {
        channel_id: ChannelId,
        bot_user_id: UserId,
        ended: bool,
        item_id: String,
        playing: bool,
        position_ms: i64,
        sampled_at_ms: i64,
        epoch: i64,
        revision: i64,
    },
    /// A participant started or stopped sharing their screen, per LiveKit's
    /// `track_published`/`track_unpublished` webhooks. See
    /// `docs/decisions/0032-voice-participant-webhooks.md`.
    VoiceScreenShareChanged {
        channel_id: ChannelId,
        user_id: UserId,
        is_sharing_screen: bool,
    },
    /// A call-audio session started, changed or ended (decision 0105), for
    /// everyone who can view the channel. `state` is `None` once it ends, and
    /// `ended` then says how: `declined`, `lapsed`, `stopped` and so on, never
    /// who. Never persisted and unnumbered; the REST route is the catch-up.
    CallAudioChanged {
        channel_id: ChannelId,
        state: Option<Box<crate::call_audio::CallAudioView>>,
        ended: Option<&'static str>,
    },
    /// The server started or finished transcribing a call (decision 0113), for
    /// everyone who can view the channel, so an idle pane re-reads its call.
    /// Carries no text; never persisted and unnumbered.
    CallTranscriptChanged {
        channel_id: ChannelId,
        transcript_id: crate::ids::CallTranscriptId,
        ended: bool,
    },
    /// A module's shared room state changed or ended (decision 0131), for everyone who can view
    /// the channel. Never persisted and unnumbered here; the room carries its own `seq`.
    ModuleRoomChanged(Arc<ModuleRoomChange>),
    /// A member's run forwarded to a connector (add-on API 7), for its principal's connections only.
    /// Lossy like a click: the run's deadline is the only catch-up.
    ConnectorRun(Arc<ConnectorRunRequest>),
    /// A line the server just kept in a call's transcript, for whoever in `audience` (the
    /// call's roster then) may read it (0113). Durable: a lagging reader resyncs over REST.
    CallTranscriptLine {
        channel_id: ChannelId,
        transcript_id: crate::ids::CallTranscriptId,
        audience: Arc<[UserId]>,
        line: Arc<crate::store::TranscriptLine>,
    },
    /// A mark or note kept on a running call's transcript, or `mark: None` when one was removed;
    /// the same `audience` and gate as [`Event::CallTranscriptLine`].
    CallTranscriptMarkChanged {
        channel_id: ChannelId,
        transcript_id: crate::ids::CallTranscriptId,
        mark_id: crate::ids::CallTranscriptMarkId,
        mark: Option<Arc<crate::store::TranscriptMark>>,
        audience: Arc<[UserId]>,
    },
    /// Ringing was started for a DM call: `caller_id` is calling whoever the
    /// other side of the `channel_id` DM is. `ring_id` names this specific
    /// attempt so a receiving client can tell it apart from an immediate
    /// retry, and so [`Event::CallRingEnded`] can name exactly which ring it
    /// concerns.
    ///
    /// Reaches only `callees`, on top of the ordinary `VIEW_CHANNEL` check:
    /// the caller already knows its own ring from the route's response.
    /// A blocked party is refused before this is ever published: `CONNECT`
    /// is one of the bits a block removes, and starting a ring is gated on
    /// it the same way minting a token already is.
    CallRinging {
        channel_id: ChannelId,
        ring_id: CallRingId,
        caller_id: UserId,
        /// Who is actually rung; the frame reaches nobody else, the caller included.
        callees: Arc<[UserId]>,
        /// What the call is, or `None` where encrypted calls are switched off.
        mode: Option<crate::voice::Mode>,
    },
    /// A ring (started by [`Event::CallRinging`]) reached a terminal state:
    /// answered, declined, canceled by the caller, or timed out unanswered.
    /// See [`CallRingOutcome`] for what each means and
    /// `voice::ring`'s own module doc for why the ring itself is tracked
    /// in memory rather than persisted.
    CallRingEnded {
        channel_id: ChannelId,
        ring_id: CallRingId,
        outcome: CallRingOutcome,
    },
    /// A group DM's roster or custom name changed. Carries only the channel
    /// id: a receiving client re-reads its DM list, which already applies
    /// per-viewer nicknames. Reaches the current participants through the
    /// ordinary `VIEW_CHANNEL` check, so it is the roster as it is now that
    /// decides, and a person who just left learns from their own request.
    DmChanged { channel_id: ChannelId },
    /// `user_id` left a group DM. Private to that account, so its other devices drop the group.
    DmLeft {
        user_id: UserId,
        channel_id: ChannelId,
    },
    /// A report was filed or resolved: the moderation queue changed and a
    /// moderator watching it should refetch.
    ///
    /// Carries nothing at all, deliberately - a report's content, reporter and
    /// subject must never fan out to a live connection the way `ReportDto`'s
    /// own doc comment already forbids over REST. `http::ws::authorization`
    /// gates this event per viewer, delivering it only to a connection whose
    /// user holds `MANAGE_MESSAGES` and withholding it from everyone else;
    /// this is the one event in the file for which that gate is a security
    /// boundary rather than a visibility nicety, since every other
    /// deployment-wide event here (`RoleChanged`, `CategoryChanged`,
    /// `MemberTimeoutChanged`) is already fine to broadcast unfiltered.
    ReportsChanged,
    /// Who waits to be let in changed. Reaches whoever holds KICK_MEMBERS and carries nothing.
    JoinRequestsChanged,
    /// An operator alert opened or recovered. Carries nothing: a holder of
    /// `MANAGE_SERVER` who has not muted alerts refetches `GET /space/alerts`.
    /// `http::ws::authorization` withholds it from everyone else.
    AdminAlertsChanged,
    /// One account's read marker in a channel moved, from any of its devices.
    ///
    /// Private to `user_id`: `http::ws::authorization` delivers it only to that
    /// account's own connections and withholds it from everyone else, so it is
    /// the signal that clears a badge on the other devices and never a read
    /// receipt (those stay deferred). Carries the marker itself rather than
    /// "changed", because the marker is monotonic and applying it needs no read.
    ReadStateChanged {
        user_id: UserId,
        channel_id: ChannelId,
        last_read_seq: i64,
        manually_unread: bool,
    },
    /// One account's per-channel notification override was set or cleared.
    ///
    /// Private to `user_id`, delivered like [`Event::ReadStateChanged`]. `None`
    /// means the channel follows the account default again.
    NotificationOverrideChanged {
        user_id: UserId,
        channel_id: ChannelId,
        preference: Option<crate::notifications::NotificationPreference>,
    },
    /// One account muted or unmuted a whole category.
    ///
    /// Private to `user_id`, delivered like [`Event::NotificationOverrideChanged`].
    CategoryMuteChanged {
        user_id: UserId,
        category_id: crate::ids::ChannelCategoryId,
        muted: bool,
    },
    /// One account's block list changed, from any of its devices.
    ///
    /// Private to `user_id`, delivered like [`Event::CategoryMuteChanged`]. It names no
    /// target: the other devices read the list back.
    BlocksChanged { user_id: UserId },
    /// One account's notification schedule, snooze, allow-lists or account default changed.
    ///
    /// Private to `user_id`, delivered like [`Event::NotificationOverrideChanged`]. Says only
    /// which state moved, so the account's other devices refetch it.
    AccountNotificationsChanged {
        user_id: UserId,
        scope: AccountNotificationScope,
    },
    /// A bot answered a member privately.
    ///
    /// Private to `recipient_id`: `http::ws::authorization` delivers it only to
    /// that account's own connections, and only while it can still view the
    /// channel. It has no `seq` and is never stored, so it can leave no gap in a
    /// channel's ordering and cannot appear in a page, a search or a `/sync`.
    EphemeralMessage {
        recipient_id: UserId,
        message: Arc<EphemeralMessage>,
    },
    /// A member pressed a button. Private to the owning bot: only its own
    /// connections receive it, and nothing is stored beyond the click row.
    InteractionCreated {
        interaction: Arc<crate::store::Interaction>,
        clicker_display_name: String,
        /// What was chosen or typed; carried by the event and never stored.
        input: Arc<crate::store::InteractionInput>,
    },
    /// A thread was locked, unlocked, named or put away. Native clients ask again what they may
    /// do there; the bots on the Discord-shaped connection are told what changed in what they see.
    ThreadChanged { channel_id: ChannelId },
    /// Who is in a thread changed. Only those bots hear it, and only of a thread they see.
    ThreadMembersChanged {
        channel_id: ChannelId,
        added: Vec<UserId>,
        removed: Vec<UserId>,
    },
    /// Somebody made an invite. Its code lets people in, so who is told is decided for each.
    InviteCreated { code: String },
    /// An invite was revoked, or its last use was taken.
    InviteEnded { code: String },
    /// A message `author_id` just sent was a command and went to its bot instead.
    ///
    /// Private to the author, whose clients drop it like a deleted one. It has no op
    /// number, since nobody else ever learns that it existed.
    CommandTaken {
        author_id: UserId,
        channel_id: ChannelId,
        message_id: MessageId,
    },
    /// The bot opened a form for a click. Private to the clicker, whose client
    /// shows it.
    InteractionForm {
        interaction: Arc<crate::store::Interaction>,
        form: Arc<crate::components::form::Form>,
    },
    /// The bot answered a click. Private to the clicker, so the pressed
    /// button can leave its pending state.
    InteractionAnswered {
        interaction: Arc<crate::store::Interaction>,
    },
    /// A device this account has not used before just signed in.
    ///
    /// Private to `user_id` and withheld from the connection of `device_id`
    /// itself, which is the one that just signed in. Durable rather than
    /// ephemeral: it is rare and a security notice, so it must not be the
    /// thing a lagging socket skips past.
    NewDeviceSignIn {
        user_id: UserId,
        device_id: DeviceId,
        device_name: String,
        client_kind: Option<String>,
        signed_in_at: i64,
    },
    /// A moderator moved `user_id` from one call to another. Private to the moved account, whose
    /// clients switch rooms; everyone else learns of it from the ordinary join and leave events.
    VoiceMoved {
        user_id: UserId,
        from_channel_id: ChannelId,
        to_channel_id: ChannelId,
        to_channel_name: String,
        moved_by_id: UserId,
        moved_by_name: String,
    },
    /// The server ended `user_id`'s call in `channel_id`, for `reason`. Private to that account,
    /// so the device that was in the call can say why it is not any more.
    VoiceRemoved {
        user_id: UserId,
        channel_id: ChannelId,
        reason: VoiceRemovalReason,
    },
    /// Someone started a call, joined one or went live in a channel `user_id` asked to hear about
    /// (decision 0107). Private to `user_id`; who hears it and how often is settled before.
    VoiceNotice {
        user_id: UserId,
        channel_id: ChannelId,
        actor_id: UserId,
        activity: crate::voice_notify::Activity,
    },
    /// Someone played a soundboard clip in a call `user_id` is in (decision 0118). Private to
    /// `user_id`: the play route publishes one per participant. Ephemeral, no catch-up.
    SoundboardPlayed {
        user_id: UserId,
        channel_id: ChannelId,
        clip_id: crate::ids::SoundClipId,
        player_id: UserId,
    },
    /// A line `user_id` asked to speak with `/tts` was accepted and then failed (decision 0142).
    /// Private to `user_id`, who typed it. Ephemeral: never persisted, no catch-up.
    TtsFailed {
        user_id: UserId,
        channel_id: ChannelId,
    },
    /// `user_id` said the wake phrase alone in a call transcript, so a command may follow.
    /// Private to `user_id`. Ephemeral: never persisted, no catch-up.
    VoiceCommandHeard {
        user_id: UserId,
        channel_id: ChannelId,
    },
    /// Who a spoken "kick" or "timeout" could mean, offered to the speaker's account only.
    /// Ephemeral: never persisted, no catch-up, and it grants nothing.
    VoiceCommandConfirm(Arc<SpokenConfirm>),
    /// Who is in an encrypted call. Durable: a missed one leaves keys going to somebody who left.
    CallCard(Arc<CallCardNews>),
    /// Its sealed keys. Ephemeral: every app compares key numbers and asks for what it lacks.
    CallKeys(Arc<CallKeyNews>),
    /// A voice session closed. Internal: only the module event consumer reads
    /// it, and no websocket frame is ever built from it.
    VoiceSessionClosed {
        session_id: i64,
        user_id: UserId,
        channel_id: ChannelId,
        joined_at_ms: i64,
        left_at_ms: i64,
        alone_ms: i64,
    },
    /// Asks every socket the front door keeps to leave. Internal like the one above, and sent by
    /// [`crate::hub::Hub::order_to_park`] alone.
    Park(crate::sleep::parking::Order),
    /// A moderation event with its number, added by [`crate::hub::Hub::publish`]
    /// and never built by a handler. See `hub::moderation_seq`.
    Stamped { seq: u64, event: Box<Event> },
}
