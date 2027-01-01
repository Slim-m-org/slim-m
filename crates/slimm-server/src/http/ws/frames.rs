// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The wire envelope: every frame shape the WebSocket sends or accepts.
//!
//! Split out of `super` (the connect/authenticate/authorize/serve loop) once
//! that file reached the 500-line hard ceiling; the two halves were already
//! marked apart by their own `// --- Envelope ---` / `// --- Connection ---`
//! section comments before this existed.

use serde::Serialize;

use super::canvas_wire;
use super::tally_frames::{OwnVoteDto, PollOptionCountDto, ReactionCountDto};
use crate::http::channels::ChannelDto;
use crate::http::ephemeral_messages::EphemeralMessageDto;
use crate::http::messages::MessageDto;

#[derive(Serialize)]
#[serde(tag = "type")]
pub(super) enum ServerFrame {
    #[serde(rename = "hello")]
    Hello { protocol: u32, moderation_seq: u64 },
    #[serde(rename = "message.created")]
    MessageCreated {
        channel_id: String,
        seq: i64,
        message: MessageDto,
    },
    #[serde(rename = "message.edited")]
    MessageEdited {
        channel_id: String,
        /// The *message's* order key, unmoved by an edit. Not `op_seq`.
        seq: i64,
        #[serde(skip_serializing_if = "Option::is_none")]
        op_seq: Option<i64>,
        message: MessageDto,
    },
    #[serde(rename = "message.deleted")]
    MessageDeleted {
        channel_id: String,
        message_id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        op_seq: Option<i64>,
    },
    #[serde(rename = "reactions.changed")]
    ReactionsChanged {
        channel_id: String,
        message_id: String,
        reactions: Vec<ReactionCountDto>,
        version: i64,
    },
    #[serde(rename = "code_run.changed")]
    CodeRunChanged {
        channel_id: String,
        message_id: String,
        block_index: i64,
        module_id: String,
        command: String,
        ok: bool,
        output: String,
        ran_by: Option<String>,
        ran_at: i64,
    },
    /// Every run stored against this message was dropped because its content
    /// just changed; see [`crate::hub::MessageEvent::CodeRunsCleared`].
    #[serde(rename = "code_runs.cleared")]
    CodeRunsCleared {
        channel_id: String,
        message_id: String,
    },
    #[serde(rename = "thread.updated")]
    ThreadUpdated {
        channel_id: String,
        parent_message_id: String,
        thread_channel_id: String,
        reply_count: i64,
        #[serde(skip_serializing_if = "Option::is_none")]
        last_reply_at: Option<i64>,
    },
    #[serde(rename = "message.pinned")]
    MessagePinned {
        channel_id: String,
        message_id: String,
        pinned_by: Option<String>,
        pinned_at: i64,
    },
    #[serde(rename = "message.unpinned")]
    MessageUnpinned {
        channel_id: String,
        message_id: String,
    },
    #[serde(rename = "poll.voted")]
    PollVoted {
        channel_id: String,
        message_id: String,
        options: Vec<PollOptionCountDto>,
        #[serde(skip_serializing_if = "Option::is_none")]
        runoff: Option<super::super::polls::RunoffDto>,
        version: i64,
        #[serde(skip_serializing_if = "Option::is_none")]
        ended_at: Option<i64>,
        #[serde(flatten)]
        own_vote: Option<OwnVoteDto>,
    },
    #[serde(rename = "message.components")]
    MessageComponentsChanged {
        channel_id: String,
        message_id: String,
        components: Vec<crate::components::ComponentRow>,
        /// The layout they stand in now; absent when the message has none.
        #[serde(skip_serializing_if = "Option::is_none")]
        layout: Option<Vec<crate::http::messages::message_layouts::PieceDto>>,
    },
    #[serde(rename = "message.link_previews_removed")]
    MessageLinkPreviewsRemoved {
        channel_id: String,
        message_id: String,
        op_seq: i64,
    },
    #[serde(rename = "message.voice_transcript")]
    MessageVoiceTranscript {
        channel_id: String,
        message_id: String,
        attachment_id: String,
        status: &'static str,
        text: String,
    },
    #[serde(rename = "message.embeds")]
    MessageEmbedsChanged {
        channel_id: String,
        message_id: String,
        embeds: Vec<crate::http::embeds::EmbedDto>,
    },
    #[serde(rename = "message.attachments")]
    MessageAttachmentsChanged {
        channel_id: String,
        message_id: String,
        attachments: Vec<crate::http::messages::AttachmentDto>,
    },
    /// A member used one of this bot's controls; bot connections only.
    #[serde(rename = "interaction.created")]
    InteractionCreated(super::interaction_click_frame::InteractionClickFrame),
    /// A bot opened a form for this account's click.
    #[serde(rename = "interaction.form")]
    InteractionForm {
        interaction_id: String,
        channel_id: String,
        /// The bot that opened the form, so the sheet can say who is asking.
        bot_id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        message_id: Option<String>,
        form: crate::components::form::Form,
    },
    /// The bot answered this account's click.
    #[serde(rename = "interaction.answered")]
    InteractionAnswered {
        interaction_id: String,
        channel_id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        message_id: Option<String>,
    },
    #[serde(rename = "presence.changed")]
    PresenceChanged {
        user_id: String,
        status: String,
        /// The account's own chosen visibility, sent only to its own sockets.
        #[serde(skip_serializing_if = "Option::is_none")]
        visibility: Option<&'static str>,
        #[serde(flatten)]
        activities: crate::presence_activity::WireActivities,
        #[serde(skip_serializing_if = "Vec::is_empty")]
        devices: Vec<&'static str>,
        /// Online, with another Space on their screen; never which.
        #[serde(skip_serializing_if = "std::ops::Not::not")]
        elsewhere: bool,
    },
    #[serde(rename = "member.timeout")]
    MemberTimeoutChanged {
        user_id: String,
        until: Option<i64>,
        #[serde(skip_serializing_if = "Option::is_none")]
        seq: Option<u64>,
    },
    #[serde(rename = "voice.silence")]
    VoiceSilenceChanged {
        user_id: String,
        muted: bool,
        deafened: bool,
    },
    #[serde(rename = "join_gate.changed")]
    JoinGateChanged { user_id: Option<String> },
    #[serde(rename = "member.removed")]
    MemberRemoved {
        user_id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        seq: Option<u64>,
        #[serde(skip_serializing_if = "std::ops::Not::not")]
        deleted: bool,
    },
    #[serde(rename = "member.restored")]
    MemberRestored {
        user_id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        seq: Option<u64>,
    },
    #[serde(rename = "member.joined")]
    MemberJoined { user_id: String },
    #[serde(rename = "owner.changed")]
    OwnerChanged { user_id: String },
    #[serde(rename = "profile.changed")]
    ProfileChanged { user_id: String },
    #[serde(rename = "bot_ui.changed")]
    BotUiChanged { bot_user_id: String },
    /// A member's run for a connector to answer at `POST /connectors/me/runs/{run_id}` (add-on API 7).
    #[serde(rename = "connector.run")]
    ConnectorRun {
        run_id: String,
        module_id: String,
        deadline_ms: u64,
        request: crate::hub::RoomJson,
    },
    #[serde(rename = "typing.started")]
    TypingStarted { channel_id: String, user_id: String },
    #[serde(rename = "typing.stopped")]
    TypingStopped { channel_id: String, user_id: String },
    #[serde(rename = "role.changed")]
    RoleChanged {
        role_id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        seq: Option<u64>,
        /// `created`, `updated` or `deleted`, when the publisher knows.
        #[serde(skip_serializing_if = "Option::is_none")]
        change: Option<&'static str>,
        /// The role's name after the change, or before a delete.
        #[serde(skip_serializing_if = "Option::is_none")]
        name: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        before: Option<crate::hub::RoleLook>,
        #[serde(skip_serializing_if = "Option::is_none")]
        after: Option<crate::hub::RoleLook>,
    },
    #[serde(rename = "member.role_changed")]
    MemberRoleChanged {
        user_id: String,
        role_id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        seq: Option<u64>,
        /// Whether the role was granted (true) or revoked (false).
        granted: bool,
        #[serde(skip_serializing_if = "Option::is_none")]
        role_name: Option<String>,
    },
    #[serde(rename = "channel.created")]
    ChannelCreated { channel: ChannelDto },
    #[serde(rename = "channel.updated")]
    ChannelUpdated { channel: ChannelDto },
    #[serde(rename = "channel.deleted")]
    ChannelDeleted { channel_id: String },
    #[serde(rename = "overwrite.changed")]
    OverwriteChanged { channel_id: String },
    /// See [`crate::hub::Event::WebhooksChanged`].
    #[serde(rename = "webhooks.changed")]
    WebhooksChanged { channel_id: String },
    /// See [`crate::hub::Event::ImportedPeopleChanged`].
    #[serde(rename = "imported_people.changed")]
    ImportedPeopleChanged,
    #[serde(rename = "category.changed")]
    CategoryChanged,
    #[serde(rename = "space.settings_changed")]
    SpaceSettingsChanged,
    #[serde(rename = "space.themes_changed")]
    SpaceThemesChanged,
    #[serde(rename = "emoji.changed")]
    EmojiChanged,
    #[serde(rename = "voice.activity")]
    VoiceActivityChanged { channel_id: String },
    /// See `docs/decisions/0032-voice-participant-webhooks.md`.
    #[serde(rename = "voice.participant_joined")]
    VoiceParticipantJoined { channel_id: String, user_id: String },
    #[serde(rename = "voice.participant_left")]
    VoiceParticipantLeft { channel_id: String, user_id: String },
    /// See [`crate::hub::Event::WatchTick`].
    #[serde(rename = "watch.tick")]
    WatchTick {
        channel_id: String,
        bot_user_id: String,
        ended: bool,
        item_id: String,
        playing: bool,
        position_ms: i64,
        sampled_at_ms: i64,
        epoch: i64,
        revision: i64,
    },
    #[serde(rename = "voice.screen_share_changed")]
    VoiceScreenShareChanged {
        channel_id: String,
        user_id: String,
        is_sharing_screen: bool,
    },
    /// A call-audio session changed, or ended when `state` is null; see
    /// [`crate::hub::Event::CallAudioChanged`].
    #[serde(rename = "voice.call_audio")]
    VoiceCallAudio {
        channel_id: String,
        state: Option<Box<crate::call_audio::CallAudioView>>,
        #[serde(skip_serializing_if = "Option::is_none")]
        ended: Option<&'static str>,
    },
    /// A module's room state changed, or the room ended when `state` is null;
    /// see [`crate::hub::Event::ModuleRoomChanged`].
    #[serde(rename = "module.room")]
    ModuleRoom {
        channel_id: String,
        module_id: String,
        seq: u64,
        state: Option<crate::hub::RoomJson>,
        #[serde(skip_serializing_if = "Option::is_none")]
        scene: Option<crate::hub::RoomJson>,
        #[serde(skip_serializing_if = "Option::is_none")]
        ended: Option<&'static str>,
    },
    /// The server started or finished transcribing a call; see
    /// [`crate::hub::Event::CallTranscriptChanged`].
    #[serde(rename = "call.transcript_changed")]
    VoiceCallTranscript {
        channel_id: String,
        transcript_id: String,
        ended: bool,
    },
    /// A line just kept in a call's transcript, for the people in the call who may read it;
    /// see [`crate::hub::Event::CallTranscriptLine`].
    #[serde(rename = "call.transcript_line")]
    CallTranscriptLine {
        channel_id: String,
        transcript_id: String,
        line: crate::http::voice::voice_transcripts::LineDto,
    },
    /// A mark or note kept on, or removed from, a running call's transcript.
    #[serde(rename = "call.transcript_mark")]
    CallTranscriptMark(super::call_mark_frames::MarkFrame),
    /// A member played a soundboard clip in a call this connection's account is in;
    /// see [`crate::hub::Event::SoundboardPlayed`].
    #[serde(rename = "soundboard.played")]
    SoundboardPlayed {
        channel_id: String,
        clip_id: String,
        player_id: String,
    },
    /// A line this account asked `/tts` to speak failed after it was accepted;
    /// see [`crate::hub::Event::TtsFailed`].
    #[serde(rename = "tts.failed")]
    TtsFailed { channel_id: String },
    /// This account said the wake phrase in a call; see [`crate::hub::Event::VoiceCommandHeard`].
    #[serde(rename = "voice.command_heard")]
    VoiceCommandHeard { channel_id: String },
    /// Who a spoken "kick" or "timeout" could mean; see [`crate::hub::Event::VoiceCommandConfirm`].
    #[serde(rename = "voice.command_confirm")]
    VoiceCommandConfirm(super::spoken_confirm_frame::ConfirmFrame),
    /// A DM call ring started; see [`crate::hub::Event::CallRinging`].
    #[serde(rename = "call.ringing")]
    CallRinging {
        channel_id: String,
        ring_id: String,
        caller_id: String,
        /// Whether the call is end-to-end encrypted; absent where the server has none that are.
        #[serde(skip_serializing_if = "Option::is_none")]
        encrypted: Option<bool>,
        /// Why it is not: `channel`, `space`, `app` or `agreed`.
        #[serde(skip_serializing_if = "Option::is_none")]
        normal_because: Option<&'static str>,
    },
    /// Somebody's app has a card in this encrypted call; see [`crate::hub::Event::CallCard`].
    #[serde(rename = "call.card")]
    CallCard(super::call_key_frames::CardFrame),
    /// The server's word that a card's owner left the encrypted call.
    #[serde(rename = "call.card_gone")]
    CallCardGone(super::call_key_frames::CardGoneFrame),
    /// Somebody wanted in with an app that cannot encrypt.
    #[serde(rename = "call.kept_out")]
    CallKeptOut(super::call_key_frames::KeptOutFrame),
    /// A sender's newest key, sealed for this account's card; see [`crate::hub::Event::CallKeys`].
    #[serde(rename = "call.keys")]
    CallKeys(super::call_key_frames::KeysFrame),
    /// The owner of `from_card` lacks this account's newest key.
    #[serde(rename = "call.keys_wanted")]
    CallKeysWanted(super::call_key_frames::KeysWantedFrame),
    /// A DM call ring reached a terminal state; see
    /// [`crate::hub::Event::CallRingEnded`]. `outcome` is one of
    /// `answered`, `declined`, `canceled`, `timed_out`.
    #[serde(rename = "call.ring_ended")]
    CallRingEnded {
        channel_id: String,
        ring_id: String,
        outcome: String,
    },
    /// A group DM's roster or name changed; see [`crate::hub::Event::DmChanged`].
    #[serde(rename = "dm.changed")]
    DmChanged { channel_id: String },
    #[serde(rename = "canvas.object.placed")]
    CanvasObjectPlaced(canvas_wire::ObjectPlaced),
    #[serde(rename = "canvas.objects.removed")]
    CanvasObjectsRemoved(canvas_wire::ObjectsRemoved),
    #[serde(rename = "canvas.cleared")]
    CanvasCleared(canvas_wire::Cleared),
    /// A distinct type so a client that predates scoped clears ignores it rather than clearing everything.
    /// Locked objects the clear left standing; fewer ids than `spared_count` means refetch.
    #[serde(rename = "canvas.cleared_scoped")]
    CanvasClearedScoped(canvas_wire::ClearedScoped),
    #[serde(rename = "canvas.objects.restored")]
    CanvasObjectsRestored(canvas_wire::ObjectsRestored),
    #[serde(rename = "canvas.cursor.moved")]
    CanvasCursorMoved(canvas_wire::CursorMoved),
    #[serde(rename = "canvas.stroke_preview.updated")]
    CanvasStrokePreview(canvas_wire::StrokePreview),
    #[serde(rename = "canvas.object_preview.updated")]
    CanvasObjectPreview(canvas_wire::ObjectPreview),
    #[serde(rename = "canvas.media_slot_preview.updated")]
    CanvasMediaSlotPreview(canvas_wire::MediaSlotPreview),
    #[serde(rename = "canvas.screen_annotation.updated")]
    CanvasScreenAnnotation(canvas_wire::ScreenAnnotation),
    #[serde(rename = "canvas.view.updated")]
    CanvasView(canvas_wire::View),
    #[serde(rename = "canvas.object.moved")]
    CanvasObjectMoved(canvas_wire::ObjectMoved),
    #[serde(rename = "canvas.object.reordered")]
    CanvasObjectReordered(canvas_wire::ObjectReordered),
    #[serde(rename = "canvas.object.edited")]
    CanvasObjectEdited(canvas_wire::ObjectEdited),
    #[serde(rename = "canvas.media_slot.changed")]
    CanvasMediaSlotChanged(canvas_wire::MediaSlotChanged),
    /// A canvas object was locked in place or unlocked.
    #[serde(rename = "canvas.object.lock_changed")]
    CanvasObjectLockChanged(canvas_wire::ObjectLockChanged),
    /// A comment thread on a canvas object changed; `action` says how.
    #[serde(rename = "canvas.comment.changed")]
    CanvasCommentChanged(canvas_wire::CommentChanged),
    /// A module tile's shared frame changed; `output` is the scene every viewer draws.
    #[serde(rename = "canvas.tile.scene_changed")]
    CanvasTileSceneChanged(canvas_wire::TileSceneChanged),
    /// A user started or stopped being shown as viewing a board.
    #[serde(rename = "canvas.viewer.changed")]
    CanvasViewerChanged(canvas_wire::ViewerChanged),
    /// The moderation queue changed: a report was filed or resolved. Carries
    /// nothing beyond the type tag; see [`crate::hub::Event::ReportsChanged`]
    /// for why. Delivered only to a connection whose user holds
    /// `MANAGE_MESSAGES`, per `http::ws::authorization` - this is a security
    /// boundary, not a visibility nicety.
    #[serde(rename = "reports.changed")]
    ReportsChanged,
    /// Who waits to be let in changed; see [`crate::hub::Event::JoinRequestsChanged`].
    #[serde(rename = "join_requests.changed")]
    JoinRequestsChanged,
    /// An operator alert opened or recovered; see [`crate::hub::Event::AdminAlertsChanged`].
    /// Delivered only to unmuted holders of `MANAGE_SERVER`.
    #[serde(rename = "admin_alerts.changed")]
    AdminAlertsChanged,
    /// See [`crate::hub::Event::ImportChanged`]. Delivered only to the owner of the Space.
    #[serde(rename = "discord_import.changed")]
    ImportChanged,
    /// The account's read marker in a channel moved on some device; see
    /// [`crate::hub::Event::ReadStateChanged`]. Delivered only to that
    /// account's own connections.
    #[serde(rename = "read_state.changed")]
    ReadStateChanged {
        channel_id: String,
        last_read_seq: i64,
        manually_unread: bool,
    },
    /// The account's override for a channel was set or cleared on some
    /// device; see [`crate::hub::Event::NotificationOverrideChanged`].
    /// `preference` is null once the channel follows the account default.
    #[serde(rename = "notification_override.changed")]
    NotificationOverrideChanged {
        channel_id: String,
        preference: Option<String>,
    },
    /// The account muted or unmuted a category on some device; see
    /// [`crate::hub::Event::CategoryMuteChanged`].
    #[serde(rename = "category_mute.changed")]
    CategoryMuteChanged { category_id: String, muted: bool },
    /// The account's block list changed on some device; see
    /// [`crate::hub::Event::BlocksChanged`]. Names nobody: read `/blocks` back.
    #[serde(rename = "blocks.changed")]
    BlocksChanged {},
    /// The host asks the owner something, or has its answer; see
    /// [`crate::hub::Event::HostChanged`]. Read `/host` back.
    #[serde(rename = "host.changed")]
    HostChanged {},
    /// The account's notification schedule or default changed on some device; see
    /// [`crate::hub::Event::AccountNotificationsChanged`].
    #[serde(rename = "account_notifications.changed")]
    AccountNotificationsChanged { scope: &'static str },
    /// A bot's private answer to this account; see
    /// [`crate::hub::BotReply::EphemeralMessage`]. Carries no `seq`.
    #[serde(rename = "message.ephemeral")]
    MessageEphemeral {
        channel_id: String,
        message: EphemeralMessageDto,
    },
    /// A device this account has not used before signed in; see
    /// [`crate::hub::Event::NewDeviceSignIn`]. Delivered only to the
    /// account's other devices.
    #[serde(rename = "device.signed_in")]
    NewDeviceSignIn {
        device_id: String,
        device_name: String,
        client_kind: Option<String>,
        signed_in_at: i64,
    },
    /// This account's sealed list of Spaces changed on another device; see
    /// [`crate::hub::Event::SpaceListChanged`]. Says nothing else: read `/me/space-list` back.
    #[serde(rename = "space_list.changed")]
    SpaceListChanged {},
    /// A moderator moved this account to another call; see
    /// [`crate::hub::Event::VoiceMoved`]. Delivered only to that account.
    #[serde(rename = "voice.moved")]
    VoiceMoved {
        from_channel_id: String,
        to_channel_id: String,
        to_channel_name: String,
        moved_by_id: String,
        moved_by_name: String,
    },
    /// The server ended this account's call in `channel_id`; see
    /// [`crate::hub::Event::VoiceRemoved`]. Delivered only to that account.
    #[serde(rename = "voice.removed")]
    VoiceRemoved {
        channel_id: String,
        reason: &'static str,
    },
    /// Someone started a call, joined one or went live in a channel this account asked to
    /// hear about; see [`crate::hub::Event::VoiceNotice`]. Delivered only to that account.
    #[serde(rename = "voice.notice")]
    VoiceNotice {
        channel_id: String,
        actor_id: String,
        activity: &'static str,
    },
    #[serde(rename = "pong")]
    Pong,
    #[serde(rename = "error")]
    Error { message: String },
}

impl ServerFrame {
    /// Attaches a moderation number to the five frames that carry one.
    pub(super) fn with_moderation_seq(mut self, number: u64) -> Self {
        match &mut self {
            Self::MemberTimeoutChanged { seq, .. }
            | Self::MemberRemoved { seq, .. }
            | Self::MemberRestored { seq, .. }
            | Self::RoleChanged { seq, .. }
            | Self::MemberRoleChanged { seq, .. } => *seq = Some(number),
            _ => {}
        }
        self
    }
}
