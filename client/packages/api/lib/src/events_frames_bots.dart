// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'events.dart';

// The bot- and module-facing `ServerEvent` frames and those for one account's own sockets, split from `events_frames.dart` for the line budget.

/// A bot answered this account privately. Delivered only to the account's own
/// sockets and never replayed, so a receiver keeps it in memory and drops it
/// on dismissal or reload. See docs/decisions/0037-ephemeral-bot-messages.md.
class MessageEphemeral extends ServerEvent {
  const MessageEphemeral({required this.channelId, required this.message});

  final String channelId;
  final EphemeralMessage message;
}

/// A bot replaced or cleared the buttons on its message. Carries the whole
/// current list, so a receiver replaces rather than merges.
class MessageComponentsChanged extends ServerEvent {
  const MessageComponentsChanged({
    required this.channelId,
    required this.messageId,
    required this.components,
    this.layout = const [],
  });

  final String channelId;
  final String messageId;
  final List<ComponentRow> components;

  /// The layout they stand in now; empty when the message has none.
  final List<LayoutPiece> layout;
}

/// A bot replaced or cleared the embeds on its message by editing it; the
/// whole current list, so a receiver replaces rather than merges.
class MessageEmbedsChanged extends ServerEvent {
  const MessageEmbedsChanged({
    required this.channelId,
    required this.messageId,
    required this.embeds,
  });

  final String channelId;
  final String messageId;
  final List<Embed> embeds;
}

/// A bot changed the files of its message by editing it; the whole current
/// list, so a receiver replaces rather than merges.
class MessageAttachmentsChanged extends ServerEvent {
  const MessageAttachmentsChanged({
    required this.channelId,
    required this.messageId,
    required this.attachments,
  });

  final String channelId;
  final String messageId;
  final List<Attachment> attachments;
}

/// A webhook of [channelId] was made, renamed, given a new address or revoked.
/// Reaches only who manages the server and sees the channel.
class WebhooksChanged extends ServerEvent {
  const WebhooksChanged({required this.channelId});

  final String channelId;
}

/// A voice message's transcript started, finished or failed. Lossy: reading
/// the message is the catch-up.
class MessageVoiceTranscript extends ServerEvent {
  const MessageVoiceTranscript({
    required this.channelId,
    required this.messageId,
    required this.attachmentId,
    required this.transcript,
  });

  final String channelId;
  final String messageId;
  final String attachmentId;
  final VoiceTranscript transcript;
}

/// The bot answered this account's button press, so the button can stop
/// showing as pending. See docs/decisions/0039-bot-message-buttons.md.
class InteractionAnswered extends ServerEvent {
  const InteractionAnswered({
    required this.interactionId,
    required this.channelId,
    this.messageId,
  });

  final String interactionId;
  final String channelId;

  /// Absent when the answered use was a call control, which names no message.
  final String? messageId;
}

/// A bot opened a form for this account's press. The press counts as answered
/// and the client shows [form]; submitting it names [interactionId]. See
/// docs/decisions/0083-bot-token-reissue-select-menus-and-forms.md.
class InteractionForm extends ServerEvent {
  const InteractionForm({
    required this.interactionId,
    required this.channelId,
    required this.form,
    this.messageId,
    this.botId,
  });

  final String interactionId;
  final String channelId;
  final String? messageId;
  final BotForm form;

  /// Absent from an older server, which did not say which bot opened the form.
  final String? botId;
}

/// A module's room state in [channelId] changed (decision 0131), or the room
/// ended when [state] is null; [ended] then says how (`ended`, `call_ended`,
/// `channel_removed`, `module_off`, `idle`).
class ModuleRoomChanged extends ServerEvent {
  const ModuleRoomChanged({
    required this.channelId,
    required this.moduleId,
    required this.seq,
    required this.state,
    this.scene,
    this.ended,
  });

  final String channelId;
  final String moduleId;
  final int seq;
  final Object? state;

  /// See [roomSceneText].
  final String? scene;
  final String? ended;
}

/// Someone started a call, joined one or went live in a voice channel this account asked to
/// hear about. Delivered only to that account, after the server applied every exclusion.
class VoiceNotice extends ServerEvent {
  const VoiceNotice({
    required this.channelId,
    required this.actorId,
    required this.activity,
  });

  final String channelId;
  final String actorId;
  final VoiceActivity activity;
}

enum VoiceActivity {
  /// The first person joined an empty channel.
  callStarted,
  joined,
  streaming,
}

/// A moderator moved this account to another voice channel. Delivered only to
/// the moved account's sockets.
class VoiceMoved extends ServerEvent {
  const VoiceMoved({
    required this.fromChannelId,
    required this.toChannelId,
    required this.toChannelName,
    required this.movedById,
    required this.movedByName,
  });

  final String fromChannelId;
  final String toChannelId;
  final String toChannelName;
  final String movedById;
  final String movedByName;
}

/// A device this account has not used before just signed in. Delivered only
/// to the account's other sockets, never to the device that signed in.
class NewDeviceSignIn extends ServerEvent {
  const NewDeviceSignIn({
    required this.deviceId,
    required this.deviceName,
    required this.signedInAt,
    this.clientKind,
  });

  final String deviceId;
  final String deviceName;

  /// "ios", "android", "desktop" or "web", or null when the device did not say.
  final String? clientKind;

  /// Unix milliseconds.
  final int signedInAt;
}

/// A bot replaced its message menu entries or call controls; refetch the bot
/// UI of any open channel, which applies that channel's own visibility.
class BotUiChanged extends ServerEvent {
  const BotUiChanged({required this.botUserId});

  final String botUserId;
}

/// This account's read marker in a channel moved on some device (a read, or a message it sent there).
/// Delivered only to the account's own sockets, so it clears a badge and is never a read receipt.
/// [lastReadSeq] only moves forward, so a receiver applies it as a max.
class ReadStateChanged extends ServerEvent {
  const ReadStateChanged({
    required this.channelId,
    required this.lastReadSeq,
    this.manuallyUnread = false,
  });

  final String channelId;
  final int lastReadSeq;

  /// Whether the channel is now marked unread by hand; false for a read and from an older server.
  final bool manuallyUnread;
}

/// This account's override for a channel was set or cleared on some device, delivered only to its own sockets.
/// A null [preference] means the channel follows the account default again.
class NotificationOverrideChanged extends ServerEvent {
  const NotificationOverrideChanged({
    required this.channelId,
    required this.preference,
  });

  final String channelId;
  final NotificationPreference? preference;
}

/// This account's locked list of Spaces changed on another device; it is read back from the server.
class SpaceListChanged extends ServerEvent {
  const SpaceListChanged();
}

/// This account's block list changed on some device; the list is read back from the server.
class BlocksChanged extends ServerEvent {
  const BlocksChanged();
}

/// The host of this Space asks its owner something, or has the answer; `GET /host` says what.
class HostChanged extends ServerEvent {
  const HostChanged();
}

/// This account's notification schedule, snooze, allow-lists or account default changed on some device.
/// Delivered only to the account's own sockets; [scope] is `schedule` or `preference`.
class AccountNotificationsChanged extends ServerEvent {
  const AccountNotificationsChanged({required this.scope});

  final String scope;
}

/// This account muted or unmuted a category on some device. Delivered only to the account's own sockets.
class CategoryMuteChanged extends ServerEvent {
  const CategoryMuteChanged({required this.categoryId, required this.muted});

  final String categoryId;
  final bool muted;
}
