// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'events.dart';
import 'events_call_keys.dart';
import 'models.dart';
import 'events_tallies.dart';

/// Handshake, keepalive and error frames.
ServerEvent? coreFrame(Map<String, dynamic> decoded) {
  return switch (decoded['type']) {
    'hello' => HelloEvent(protocol: decoded['protocol'] as int? ?? 0),
    'category.changed' => const CategoryChanged(),
    'space.settings_changed' => const SpaceSettingsChanged(),
    'imported_people.changed' => const ImportedPeopleChanged(),
    'space.themes_changed' => const SpaceThemesChanged(),
    'emoji.changed' => const EmojiChanged(),
    'reports.changed' => const ReportsChanged(),
    'join_requests.changed' => const JoinRequestsChanged(),
    'admin_alerts.changed' => const AdminAlertsChanged(),
    'discord_import.changed' => const DiscordImportChanged(),
    'pong' => const PongEvent(),
    'error' => ErrorEvent(decoded['message'] as String? ?? 'unknown'),
    'dm.changed' when decoded['channel_id'] is String =>
      DmChanged(channelId: decoded['channel_id'] as String),
    'webhooks.changed' when decoded['channel_id'] is String =>
      WebhooksChanged(channelId: decoded['channel_id'] as String),
    'tts.failed' when decoded['channel_id'] is String => TtsFailed(
        channelId: decoded['channel_id'] as String,
      ),
    'voice.command_heard' when decoded['channel_id'] is String =>
      VoiceCommandHeard(channelId: decoded['channel_id'] as String),
    'voice.command_confirm' => VoiceCommandConfirm.tryParse(decoded),
    _ => null,
  };
}

/// Message lifecycle, reaction, pin, thread and poll frames.
ServerEvent? messageFrame(Map<String, dynamic> decoded) {
  final message = decoded['message'];
  return switch (decoded['type']) {
    'message.created' when message is Map<String, dynamic> => MessageCreated(
        Message.fromJson(message),
      ),
    'message.edited' when message is Map<String, dynamic> => MessageEdited(
        Message.fromJson(message),
        opSeq: decoded['op_seq'] as int?,
      ),
    'message.deleted'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String =>
      MessageDeleted(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
        opSeq: decoded['op_seq'] as int?,
      ),
    'reactions.changed'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String &&
            decoded['reactions'] is List =>
      ReactionsChanged(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
        reactions: (decoded['reactions'] as List<dynamic>)
            .map((r) => ReactionTally.fromJson(r as Map<String, dynamic>))
            .toList(growable: false),
        version: decoded['version'] as int?,
      ),
    // The frame's fields are a CodeRun plus the channel/message it belongs to.
    'code_run.changed'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String &&
            decoded['block_index'] is int =>
      CodeRunChanged(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
        run: CodeRun.fromJson(decoded),
      ),
    'code_runs.cleared'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String =>
      CodeRunsCleared(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
      ),
    'message.link_previews_removed'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String =>
      MessageLinkPreviewsRemoved(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
        opSeq: decoded['op_seq'] as int?,
      ),
    'thread.updated'
        when decoded['channel_id'] is String &&
            decoded['parent_message_id'] is String &&
            decoded['thread_channel_id'] is String &&
            decoded['reply_count'] is int =>
      ThreadUpdated(
        channelId: decoded['channel_id'] as String,
        parentMessageId: decoded['parent_message_id'] as String,
        threadChannelId: decoded['thread_channel_id'] as String,
        replyCount: decoded['reply_count'] as int,
        lastReplyAt: decoded['last_reply_at'] as int?,
      ),
    'message.pinned'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String &&
            decoded['pinned_at'] is int =>
      MessagePinned(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
        pinnedBy: decoded['pinned_by'] as String?,
        pinnedAt: decoded['pinned_at'] as int,
      ),
    'message.unpinned'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String =>
      MessageUnpinned(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
      ),
    'poll.voted'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String &&
            decoded['options'] is List =>
      _pollVoted(decoded),
    _ => null,
  };
}

PollVoted _pollVoted(Map<String, dynamic> decoded) => PollVoted(
      channelId: decoded['channel_id'] as String,
      messageId: decoded['message_id'] as String,
      options: (decoded['options'] as List<dynamic>)
          .map((o) => PollOptionTally.fromJson(o as Map<String, dynamic>))
          .toList(growable: false),
      runoff: switch (decoded['runoff']) {
        final Map<String, dynamic> runoff => PollRunoff.fromJson(runoff),
        _ => null,
      },
      version: decoded['version'] as int?,
      endedAt: decoded['ended_at'] as int?,
      votedOption: decoded['voted_option'] as int?,
      votedRanking: switch (decoded['voted_ranking']) {
        final List<dynamic> ranking => List<int>.from(ranking),
        _ => null,
      },
      votedOptions: switch (decoded['voted_options']) {
        final List<dynamic> picks => List<int>.from(picks),
        _ => null,
      },
    );

/// Typing, read state, interactive component and ephemeral frames.
ServerEvent? overlayFrame(Map<String, dynamic> decoded) {
  return switch (decoded['type']) {
    'typing.started'
        when decoded['channel_id'] is String && decoded['user_id'] is String =>
      TypingStarted(
        channelId: decoded['channel_id'] as String,
        userId: decoded['user_id'] as String,
      ),
    'typing.stopped'
        when decoded['channel_id'] is String && decoded['user_id'] is String =>
      TypingStopped(
        channelId: decoded['channel_id'] as String,
        userId: decoded['user_id'] as String,
      ),
    'read_state.changed'
        when decoded['channel_id'] is String &&
            decoded['last_read_seq'] is int =>
      ReadStateChanged(
        channelId: decoded['channel_id'] as String,
        lastReadSeq: decoded['last_read_seq'] as int,
        manuallyUnread: decoded['manually_unread'] == true,
      ),
    'notification_override.changed' when decoded['channel_id'] is String =>
      NotificationOverrideChanged(
        channelId: decoded['channel_id'] as String,
        preference: decoded['preference'] is String
            ? NotificationPreference.parse(decoded['preference'] as String)
            : null,
      ),
    'blocks.changed' => const BlocksChanged(),
    'space_list.changed' => const SpaceListChanged(),
    'host.changed' => const HostChanged(),
    'account_notifications.changed' when decoded['scope'] is String =>
      AccountNotificationsChanged(scope: decoded['scope'] as String),
    'category_mute.changed'
        when decoded['category_id'] is String && decoded['muted'] is bool =>
      CategoryMuteChanged(
        categoryId: decoded['category_id'] as String,
        muted: decoded['muted'] as bool,
      ),
    'interaction.answered'
        when decoded['interaction_id'] is String &&
            decoded['channel_id'] is String =>
      InteractionAnswered(
        interactionId: decoded['interaction_id'] as String,
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String?,
      ),
    'interaction.form'
        when decoded['interaction_id'] is String &&
            decoded['channel_id'] is String &&
            decoded['form'] is Map<String, dynamic> =>
      InteractionForm(
        interactionId: decoded['interaction_id'] as String,
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String?,
        botId: decoded['bot_id'] as String?,
        form: BotForm.fromJson(decoded['form'] as Map<String, dynamic>),
      ),
    'message.ephemeral'
        when decoded['channel_id'] is String &&
            decoded['message'] is Map<String, dynamic> =>
      MessageEphemeral(
        channelId: decoded['channel_id'] as String,
        message: EphemeralMessage.fromJson(
          decoded['message'] as Map<String, dynamic>,
        ),
      ),
    _ => _messageExtrasFrame(decoded),
  };
}

/// Frames that change what hangs off a message already sent.
ServerEvent? _messageExtrasFrame(Map<String, dynamic> decoded) {
  return switch (decoded['type']) {
    'message.components'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String &&
            decoded['components'] is List =>
      MessageComponentsChanged(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
        components: ComponentRow.listFromJson(decoded['components']),
        layout: LayoutPiece.listFromJson(decoded['layout']),
      ),
    'message.voice_transcript'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String &&
            decoded['attachment_id'] is String =>
      MessageVoiceTranscript(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
        attachmentId: decoded['attachment_id'] as String,
        transcript: VoiceTranscript.fromJson(decoded),
      ),
    'message.embeds'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String &&
            decoded['embeds'] is List =>
      MessageEmbedsChanged(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
        embeds: [
          for (final e in decoded['embeds'] as List)
            Embed.fromJson(e as Map<String, dynamic>),
        ],
      ),
    'message.attachments'
        when decoded['channel_id'] is String &&
            decoded['message_id'] is String &&
            decoded['attachments'] is List =>
      MessageAttachmentsChanged(
        channelId: decoded['channel_id'] as String,
        messageId: decoded['message_id'] as String,
        attachments: [
          for (final a in decoded['attachments'] as List)
            Attachment.fromJson(a as Map<String, dynamic>),
        ],
      ),
    _ => null,
  };
}

/// Presence, member, role, channel and device frames.
ServerEvent? rosterFrame(Map<String, dynamic> decoded) {
  return switch (decoded['type']) {
    'presence.changed'
        when decoded['user_id'] is String &&
            presenceStateOf(decoded['status']) != null =>
      PresenceChanged(
        userId: decoded['user_id'] as String,
        status: presenceStateOf(decoded['status'])!,
        activities: PresenceActivity.listFromJson(
          decoded['activities'],
          decoded['activity'],
        ),
        devices: PresenceDevice.parseAll(decoded['devices']),
        elsewhere: decoded['elsewhere'] == true,
        visibility: decoded['visibility'] as String?,
      ),
    'member.timeout' when decoded['user_id'] is String => MemberTimeoutChanged(
        userId: decoded['user_id'] as String,
        // Absent and null both mean "no timeout", which is what a lift sends.
        until: decoded['until'] as int?,
      ),
    'voice.silence' when decoded['user_id'] is String =>
      VoiceSilenceChanged(userId: decoded['user_id'] as String),
    'join_gate.changed'
        when decoded['user_id'] == null || decoded['user_id'] is String =>
      JoinGateChanged(userId: decoded['user_id'] as String?),
    'member.removed' when decoded['user_id'] is String => MemberRemoved(
        userId: decoded['user_id'] as String,
      ),
    'member.restored' when decoded['user_id'] is String => MemberRestored(
        userId: decoded['user_id'] as String,
      ),
    'member.joined' when decoded['user_id'] is String => MemberJoined(
        userId: decoded['user_id'] as String,
      ),
    'owner.changed' when decoded['user_id'] is String => OwnerChanged(
        userId: decoded['user_id'] as String,
      ),
    'profile.changed' when decoded['user_id'] is String => ProfileChanged(
        userId: decoded['user_id'] as String,
      ),
    'bot_ui.changed' when decoded['bot_user_id'] is String => BotUiChanged(
        botUserId: decoded['bot_user_id'] as String,
      ),
    'role.changed' when decoded['role_id'] is String => RoleChanged(
        roleId: decoded['role_id'] as String,
      ),
    'member.role_changed'
        when decoded['user_id'] is String && decoded['role_id'] is String =>
      MemberRoleChanged(
        userId: decoded['user_id'] as String,
        roleId: decoded['role_id'] as String,
      ),
    'channel.created' when decoded['channel'] is Map<String, dynamic> =>
      ChannelCreated(
        Channel.fromJson(decoded['channel'] as Map<String, dynamic>),
      ),
    'channel.updated' when decoded['channel'] is Map<String, dynamic> =>
      ChannelUpdated(
        Channel.fromJson(decoded['channel'] as Map<String, dynamic>),
      ),
    'channel.deleted' when decoded['channel_id'] is String => ChannelDeleted(
        channelId: decoded['channel_id'] as String,
      ),
    'overwrite.changed' when decoded['channel_id'] is String =>
      OverwriteChanged(channelId: decoded['channel_id'] as String),
    'device.signed_in'
        when decoded['device_id'] is String &&
            decoded['device_name'] is String &&
            decoded['signed_in_at'] is int =>
      NewDeviceSignIn(
        deviceId: decoded['device_id'] as String,
        deviceName: decoded['device_name'] as String,
        clientKind: decoded['client_kind'] as String?,
        signedInAt: decoded['signed_in_at'] as int,
      ),
    'voice.moved'
        when decoded['from_channel_id'] is String &&
            decoded['to_channel_id'] is String &&
            decoded['to_channel_name'] is String &&
            decoded['moved_by_id'] is String &&
            decoded['moved_by_name'] is String =>
      VoiceMoved(
        fromChannelId: decoded['from_channel_id'] as String,
        toChannelId: decoded['to_channel_id'] as String,
        toChannelName: decoded['to_channel_name'] as String,
        movedById: decoded['moved_by_id'] as String,
        movedByName: decoded['moved_by_name'] as String,
      ),
    'voice.removed' when decoded['channel_id'] is String => VoiceRemoved(
        channelId: decoded['channel_id'] as String,
        reason: switch (decoded['reason']) {
          'other_device' => VoiceRemovalReason.otherDevice,
          'afk_timeout' => VoiceRemovalReason.afkTimeout,
          _ => VoiceRemovalReason.unknown,
        },
      ),
    'voice.notice'
        when decoded['channel_id'] is String &&
            decoded['actor_id'] is String &&
            _voiceActivity(decoded['activity']) != null =>
      VoiceNotice(
        channelId: decoded['channel_id'] as String,
        actorId: decoded['actor_id'] as String,
        activity: _voiceActivity(decoded['activity'])!,
      ),
    'soundboard.played'
        when decoded['channel_id'] is String &&
            decoded['clip_id'] is String &&
            decoded['player_id'] is String =>
      SoundboardPlayed(
        channelId: decoded['channel_id'] as String,
        clipId: decoded['clip_id'] as String,
        playerId: decoded['player_id'] as String,
      ),
    _ => null,
  };
}

VoiceActivity? _voiceActivity(Object? wire) => switch (wire) {
      'call_started' => VoiceActivity.callStarted,
      'joined' => VoiceActivity.joined,
      'streaming' => VoiceActivity.streaming,
      _ => null,
    };

/// Voice participant, screen share and call-audio frames.
ServerEvent? voiceFrame(Map<String, dynamic> decoded) {
  return switch (decoded['type']) {
    'voice.activity' when decoded['channel_id'] is String =>
      VoiceActivityChanged(channelId: decoded['channel_id'] as String),
    'voice.participant_joined'
        when decoded['channel_id'] is String && decoded['user_id'] is String =>
      VoiceParticipantJoined(
        channelId: decoded['channel_id'] as String,
        userId: decoded['user_id'] as String,
      ),
    'voice.participant_left'
        when decoded['channel_id'] is String && decoded['user_id'] is String =>
      VoiceParticipantLeft(
        channelId: decoded['channel_id'] as String,
        userId: decoded['user_id'] as String,
      ),
    'voice.screen_share_changed'
        when decoded['channel_id'] is String &&
            decoded['user_id'] is String &&
            decoded['is_sharing_screen'] is bool =>
      VoiceScreenShareChanged(
        channelId: decoded['channel_id'] as String,
        userId: decoded['user_id'] as String,
        isSharingScreen: decoded['is_sharing_screen'] as bool,
      ),
    'voice.call_audio'
        when decoded['channel_id'] is String &&
            (decoded['state'] == null || decoded['state'] is Map) =>
      VoiceCallAudioChanged(
        channelId: decoded['channel_id'] as String,
        state: decoded['state'] == null
            ? null
            : CallAudioState.fromJson(decoded['state'] as Map<String, dynamic>),
        ended: decoded['ended'] as String?,
      ),
    _ => null,
  };
}

/// Module room, call transcript, watch-party and ring frames.
ServerEvent? callFrame(Map<String, dynamic> decoded) {
  return switch (decoded['type']) {
    'module.room'
        when decoded['channel_id'] is String &&
            decoded['module_id'] is String &&
            decoded['seq'] is int =>
      ModuleRoomChanged(
        channelId: decoded['channel_id'] as String,
        moduleId: decoded['module_id'] as String,
        seq: decoded['seq'] as int,
        state: decoded['state'],
        scene: roomSceneText(decoded['scene']),
        ended: decoded['ended'] as String?,
      ),
    'call.transcript_changed'
        when decoded['channel_id'] is String &&
            decoded['transcript_id'] is String =>
      CallTranscriptChanged(
        channelId: decoded['channel_id'] as String,
        transcriptId: decoded['transcript_id'] as String,
        ended: decoded['ended'] as bool? ?? false,
      ),
    'call.transcript_line'
        when decoded['channel_id'] is String &&
            decoded['transcript_id'] is String &&
            decoded['line'] is Map =>
      CallTranscriptLineAdded(
        channelId: decoded['channel_id'] as String,
        transcriptId: decoded['transcript_id'] as String,
        line: TranscriptLine.fromJson(decoded['line'] as Map<String, dynamic>),
      ),
    'call.transcript_mark'
        when decoded['channel_id'] is String &&
            decoded['transcript_id'] is String &&
            decoded['mark_id'] is String =>
      CallTranscriptMarkChanged(
        channelId: decoded['channel_id'] as String,
        transcriptId: decoded['transcript_id'] as String,
        markId: decoded['mark_id'] as String,
        mark: decoded['mark'] is Map<String, dynamic>
            ? TranscriptMark.fromJson(decoded['mark'] as Map<String, dynamic>)
            : null,
      ),
    'watch.tick'
        when decoded['channel_id'] is String &&
            decoded['bot_user_id'] is String &&
            decoded['ended'] is bool &&
            decoded['item_id'] is String &&
            decoded['playing'] is bool &&
            decoded['position_ms'] is int &&
            decoded['sampled_at_ms'] is int &&
            decoded['epoch'] is int =>
      WatchTick(
        channelId: decoded['channel_id'] as String,
        botUserId: decoded['bot_user_id'] as String,
        ended: decoded['ended'] as bool,
        itemId: decoded['item_id'] as String,
        playing: decoded['playing'] as bool,
        positionMs: decoded['position_ms'] as int,
        sampledAtMs: decoded['sampled_at_ms'] as int,
        epoch: decoded['epoch'] as int,
        revision: decoded['revision'] as int?,
      ),
    'call.ringing'
        when decoded['channel_id'] is String &&
            decoded['ring_id'] is String &&
            decoded['caller_id'] is String =>
      CallRinging(
        channelId: decoded['channel_id'] as String,
        ringId: decoded['ring_id'] as String,
        callerId: decoded['caller_id'] as String,
        mode: CallMode.tryParse(decoded),
      ),
    'call.ring_ended'
        when decoded['channel_id'] is String &&
            decoded['ring_id'] is String &&
            decoded['outcome'] is String &&
            CallOutcome.fromWire(decoded['outcome'] as String) != null =>
      CallRingEnded(
        channelId: decoded['channel_id'] as String,
        ringId: decoded['ring_id'] as String,
        outcome: CallOutcome.fromWire(decoded['outcome'] as String)!,
      ),
    _ => null,
  };
}

/// Cards and sealed keys of an encrypted call.
ServerEvent? callKeysFrame(Map<String, dynamic> decoded) {
  final news = callKeyNews(decoded);
  final (channel, call) = (decoded['channel_id'], decoded['call_id']);
  if (news == null || channel is! String || call is! String) return null;
  return CallKeysChanged(channelId: channel, callId: call, news: news);
}

/// Resolves a frame's raw `status` string to a known [PresenceState], or null
/// for anything else (including a non-string), so a future server addition
/// is ignored the same way an unrecognized frame type is rather than
/// throwing out of an enum lookup.
PresenceState? presenceStateOf(Object? raw) =>
    PresenceState.values.where((s) => s.name == raw).firstOrNull;
