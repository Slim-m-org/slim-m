// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'events.dart';

// A `part of` rather than its own library: `ServerEvent` is `sealed`, and Dart
// only allows a sealed class to be extended from inside its own library.

/// A message's reaction tallies changed. Carries the whole current set
/// rather than a delta, so a client can replace its stored counts outright
/// instead of reconciling an add or remove against what it already has.
class ReactionsChanged extends ServerEvent {
  const ReactionsChanged({
    required this.channelId,
    required this.messageId,
    required this.reactions,
    this.version,
  });

  final String channelId;
  final String messageId;
  final List<ReactionTally> reactions;

  /// Larger for a later change to this message's reactions; null from an older server.
  final int? version;
}

/// A fenced code block's shared run result changed: someone ran it, and the
/// output everyone sees under that block is now [run]. The whole current
/// result, replacing whatever was there for that block rather than a delta.
class CodeRunChanged extends ServerEvent {
  const CodeRunChanged({
    required this.channelId,
    required this.messageId,
    required this.run,
  });

  final String channelId;
  final String messageId;
  final CodeRun run;
}

/// Every stored run for this message was dropped because its content just
/// changed. No block index: an edit can add or remove a block above another
/// one and shift every later index, so the server clears the whole message
/// rather than naming a block a shifted index could get wrong.
class CodeRunsCleared extends ServerEvent {
  const CodeRunsCleared({required this.channelId, required this.messageId});

  final String channelId;
  final String messageId;
}

/// The author or a moderator removed a message's link-preview cards. One way
/// only, so a receiver hides them and keeps them hidden.
class MessageLinkPreviewsRemoved extends ServerEvent {
  const MessageLinkPreviewsRemoved({
    required this.channelId,
    required this.messageId,
    this.opSeq,
  });

  final String channelId;
  final String messageId;

  /// This removal's place in the channel's message-op stream, null against a
  /// server that has none.
  final int? opSeq;
}

/// A thread's reply summary changed: it was just opened, or gained a reply.
/// Carries the current count rather than a delta, the same "whole current
/// answer" shape [PollVoted] already uses, so a client that missed a frame
/// cannot drift.
///
/// [channelId] is the *parent* channel, not the thread's own - the channel a
/// receiving connection's gate is actually about. Unlike [ReactionsChanged]
/// the count is the same for every viewer regardless of blocking (the batch
/// reply-count load a REST fetch already uses is not per-viewer filtered
/// either), so it travels here directly rather than needing a re-derive.
class ThreadUpdated extends ServerEvent {
  const ThreadUpdated({
    required this.channelId,
    required this.parentMessageId,
    required this.threadChannelId,
    required this.replyCount,
    this.lastReplyAt,
  });

  final String channelId;
  final String parentMessageId;
  final String threadChannelId;
  final int replyCount;

  /// Unix milliseconds, or null exactly when [replyCount] is zero.
  final int? lastReplyAt;
}

/// A message was pinned.
class MessagePinned extends ServerEvent {
  const MessagePinned({
    required this.channelId,
    required this.messageId,
    required this.pinnedBy,
    required this.pinnedAt,
  });

  final String channelId;
  final String messageId;

  /// Null once that account has been anonymized, exactly as a message's own
  /// `authorId` is.
  final String? pinnedBy;
  final int pinnedAt;
}

/// A message was unpinned.
class MessageUnpinned extends ServerEvent {
  const MessageUnpinned({required this.channelId, required this.messageId});

  final String channelId;
  final String messageId;
}

/// A poll's tally changed. Carries the whole refreshed tally, never who cast
/// which vote.
class PollVoted extends ServerEvent {
  const PollVoted({
    required this.channelId,
    required this.messageId,
    required this.options,
    this.runoff,
    this.version,
    this.endedAt,
    this.votedOption,
    this.votedRanking,
  });

  final String channelId;
  final String messageId;
  final List<PollOptionTally> options;

  /// When the poll was ended early, in Unix milliseconds; null on a vote.
  final int? endedAt;

  /// The refreshed instant-runoff count, on a ranked poll only.
  final PollRunoff? runoff;

  /// Larger for a later vote on this poll; null from an older server.
  final int? version;

  /// The receiving user's own new pick, set only when their own vote caused this frame.
  final int? votedOption;

  /// The receiving user's own new ranking, alongside [votedOption] on a ranked poll.
  final List<int>? votedRanking;
}

/// A user's presence changed, from this receiving connection's point of view
/// (a user who chose to appear offline reaches everyone but themselves as
/// [PresenceState.offline]).
class PresenceChanged extends ServerEvent {
  const PresenceChanged({
    required this.userId,
    required this.status,
    PresenceActivity? activity,
    List<PresenceActivity> activities = const [],
    this.devices = const {},
    this.visibility,
  })  : _activity = activity,
        _activities = activities;

  final String userId;
  final PresenceState status;

  /// The visibility the account chose, on a frame about the receiving account
  /// itself from a server that says so; null everywhere else.
  final String? visibility;

  final PresenceActivity? _activity;
  final List<PresenceActivity> _activities;

  /// What they are playing and listening to, the game first, when they share
  /// it and this viewer may see their presence.
  List<PresenceActivity> get activities =>
      _activities.isNotEmpty || _activity == null ? _activities : [_activity];

  /// The first of [activities], for callers that show only one.
  PresenceActivity? get activity => activities.firstOrNull;

  /// The kinds of client they are connected from, when this viewer may see
  /// their presence.
  final Set<PresenceDevice> devices;
}

/// A member was timed out, or their timeout was lifted.
///
/// Deployment-wide rather than channel-scoped, and carrying the deadline
/// rather than only an id: unlike presence there is nothing per-viewer to
/// resolve, since the badge is the same fact for everyone. Without this a
/// timed-out member's composer stays enabled and their sends start failing
/// with 403, which reads as the app being broken.
class MemberTimeoutChanged extends ServerEvent {
  const MemberTimeoutChanged({required this.userId, this.until});

  final String userId;

  /// Unix milliseconds, or null for a lift.
  final int? until;
}

/// A moderator muted or deafened a member in every call, or lifted it.
class VoiceSilenceChanged extends ServerEvent {
  const VoiceSilenceChanged({required this.userId});

  final String userId;
}

/// A member accepted the rules ([userId]), or the join gate changed (null).
/// Either can move what a waiting member may see.
class JoinGateChanged extends ServerEvent {
  const JoinGateChanged({this.userId});

  final String? userId;
}

/// A member was removed from the Space.
///
/// The removed member's own sockets close on the accompanying session
/// revocation; this is how everyone else's member list drops them without
/// waiting for a refetch.
class MemberRemoved extends ServerEvent {
  const MemberRemoved({required this.userId});

  final String userId;
}

/// The mirror of [MemberRemoved]: a removed member was let back in, so a
/// roster that dropped them should refetch rather than stay stale.
class MemberRestored extends ServerEvent {
  const MemberRestored({required this.userId});

  final String userId;
}

/// Somebody actually joined the Space: registration, or an existing account
/// spending an invite code. Never sent for a restore from removal - that is
/// [MemberRestored] instead, since they are not new.
class MemberJoined extends ServerEvent {
  const MemberJoined({required this.userId});

  final String userId;
}

/// Space ownership passed to [userId], who now holds every permission. A
/// [ProfileChanged] for the same member comes with it for their `isOwner`.
class OwnerChanged extends ServerEvent {
  const OwnerChanged({required this.userId});

  final String userId;
}

/// A user changed their display name. Carries only the id, never the new
/// name: the value lives in exactly one place, a user's own profile, and a
/// receiver re-asks for it (`SlimmApiUsers.getUser`/`listUsers`) rather than
/// trusting a second copy riding this frame.
class ProfileChanged extends ServerEvent {
  const ProfileChanged({required this.userId});

  final String userId;
}

/// A bot replaced its message menu entries or call controls; refetch the bot
/// UI of any open channel, which applies that channel's own visibility.
class BotUiChanged extends ServerEvent {
  const BotUiChanged({required this.botUserId});

  final String botUserId;
}

/// Someone started typing in a channel. There is no explicit stop frame past
/// [TypingStopped]: the state also lapses on its own without a refresh.
class TypingStarted extends ServerEvent {
  const TypingStarted({required this.channelId, required this.userId});

  final String channelId;
  final String userId;
}

/// A typing indicator lapsed, or was superseded by a newer refresh.
class TypingStopped extends ServerEvent {
  const TypingStopped({required this.channelId, required this.userId});

  final String channelId;
  final String userId;
}

/// A role was created, renamed, had its permission bits changed, or was
/// deleted. Never carries the name or the bits: those are gated behind
/// MANAGE_ROLES over `GET /roles`, and this frame reaches every connection
/// regardless of whether it holds that. There is nothing to apply from the
/// id alone; a receiver re-asks what changed (its own permissions and
/// channel list, and its role list if it manages roles).
class RoleChanged extends ServerEvent {
  const RoleChanged({required this.roleId});

  final String roleId;
}

/// A role was granted to or revoked from a member. Carries both ids, which
/// is no more than `GET /members` already publishes for any caller.
class MemberRoleChanged extends ServerEvent {
  const MemberRoleChanged({required this.userId, required this.roleId});

  final String userId;
  final String roleId;
}

/// A channel was created, reaching a connection under the same
/// current-permission check [MessageCreated] already uses.
class ChannelCreated extends ServerEvent {
  const ChannelCreated(this.channel);

  final Channel channel;
}

/// A channel was renamed or had its topic replaced. Never changes what the
/// channel's permission model allows, so the same current-permission check
/// used for [ChannelCreated] is exact here too.
class ChannelUpdated extends ServerEvent {
  const ChannelUpdated(this.channel);

  final Channel channel;
}

/// A channel was soft-deleted. Gated on having been able to view it a moment
/// before, not on the ordinary current-permission check, which always
/// answers "no such channel" the instant this fires and so would reach
/// nobody.
class ChannelDeleted extends ServerEvent {
  const ChannelDeleted({required this.channelId});

  final String channelId;
}

/// A permission overwrite was set or cleared for one role or one member in
/// this channel. Never carries the allow/deny mask, the same privileged
/// detail [RoleChanged] withholds. A viewer who gains access from this exact
/// change is told; one it revokes is a known, narrow gap (see the server's
/// own notes on `http::ws::authorize`).
class OverwriteChanged extends ServerEvent {
  const OverwriteChanged({required this.channelId});

  final String channelId;
}

/// A channel category was created, renamed, repositioned, or deleted.
/// Carries no fields at all: a category is organisational only (see
/// docs/decisions/0006-channel-categories.md), so there is nothing
/// privileged to withhold and nothing per-viewer to resolve. A receiver
/// re-fetches `listChannels`, the same path [ChannelCreated],
/// [ChannelUpdated] and [ChannelDeleted] already drive.
class CategoryChanged extends ServerEvent {
  const CategoryChanged();
}

/// A Space setting `/version` shows changed, the attachment limit included; a receiver re-reads `/version`.
class SpaceSettingsChanged extends ServerEvent {
  const SpaceSettingsChanged();
}

/// A theme was published to or removed from the Space store; a receiver re-reads `/space/themes`.
class SpaceThemesChanged extends ServerEvent {
  const SpaceThemesChanged();
}

/// A custom emoji was added, renamed or removed: re-read [SlimmApi.listCustomEmoji].
class EmojiChanged extends ServerEvent {
  const EmojiChanged();
}

/// Someone's presence on a channel's voice call changed: a join, a clean
/// hangup, or the stale-heartbeat sweep evicting someone. Carries only the
/// channel id, never who - unlike [ThreadUpdated]'s reply count, a voice
/// roster is per-viewer (`listVoiceRoster` drops a hidden participant from
/// every viewer but themselves), so naming a joiner here would be a second,
/// unfiltered way to learn who is on a call. A receiver re-fetches the
/// roster, which already applies that filtering.
class VoiceActivityChanged extends ServerEvent {
  const VoiceActivityChanged({required this.channelId});

  final String channelId;
}

/// A LiveKit webhook reported someone joined [channelId]'s voice room. Only
/// arrives when the deployment has that webhook configured; see
/// docs/decisions/0032-voice-participant-webhooks.md. Gated the same way
/// [VoiceActivityChanged] is, plus the joiner's own presence visibility.
class VoiceParticipantJoined extends ServerEvent {
  const VoiceParticipantJoined({required this.channelId, required this.userId});

  final String channelId;
  final String userId;
}

/// The webhook-sourced counterpart to [VoiceParticipantJoined], for someone
/// leaving.
class VoiceParticipantLeft extends ServerEvent {
  const VoiceParticipantLeft({required this.channelId, required this.userId});

  final String channelId;
  final String userId;
}

/// [userId] started or stopped sharing their screen in [channelId]'s voice
/// room, per LiveKit's track_published/track_unpublished webhooks. Gated the
/// same way [VoiceParticipantJoined] is.
class VoiceScreenShareChanged extends ServerEvent {
  const VoiceScreenShareChanged({
    required this.channelId,
    required this.userId,
    required this.isSharingScreen,
  });

  final String channelId;
  final String userId;
  final bool isSharingScreen;
}

/// A module started hearing, or asking to hear, [channelId]'s call, or the
/// session ended when [state] is null. [ended] then says how (`declined`,
/// `lapsed`, `stopped`, ...) and never says who declined.
class VoiceCallAudioChanged extends ServerEvent {
  const VoiceCallAudioChanged({
    required this.channelId,
    required this.state,
    this.ended,
  });

  final String channelId;
  final CallAudioState? state;
  final String? ended;
}

/// A transcript of [channelId]'s call started or ended, so an open call view
/// reads it again. Lines come as [CallTranscriptLineAdded].
class CallTranscriptChanged extends ServerEvent {
  const CallTranscriptChanged({
    required this.channelId,
    required this.transcriptId,
    required this.ended,
  });

  final String channelId;
  final String transcriptId;
  final bool ended;
}

/// A DM call ring started. [callerId] is who is calling; the receiving
/// account is always the other participant of [channelId]'s DM, so this
/// reaches only the two of them.
class CallRinging extends ServerEvent {
  const CallRinging({
    required this.channelId,
    required this.ringId,
    required this.callerId,
  });

  final String channelId;

  /// Names this specific ring attempt; [CallRingEnded.ringId] echoes it back
  /// so a receiver can tell which ring reached a terminal state.
  final String ringId;
  final String callerId;
}

/// A DM call ring reached a terminal state - see [CallOutcome] for what
/// each value means.
class CallRingEnded extends ServerEvent {
  const CallRingEnded({
    required this.channelId,
    required this.ringId,
    required this.outcome,
  });

  final String channelId;
  final String ringId;
  final CallOutcome outcome;
}

/// A group DM's roster or custom name changed; re-read the DM list. Carries
/// only the channel id, matching the server's own frame.
class DmChanged extends ServerEvent {
  const DmChanged({required this.channelId});

  final String channelId;
}

/// The moderation queue or history changed: a report was filed or resolved,
/// or a moderation act was recorded. Carries nothing beyond the type tag,
/// matching the server's own frame - only a connection holding
/// MANAGE_MESSAGES ever receives one, so there is nothing per-viewer to
/// resolve and no content worth a second copy on the wire. A receiver
/// re-fetches whichever of `listOpenReports`/`moderationHistoryPage` it has open.
class ReportsChanged extends ServerEvent {
  const ReportsChanged();
}

/// An operator alert opened or recovered; only an unmuted MANAGE_SERVER holder receives it, and re-fetches `fetchAdminAlerts`.
class AdminAlertsChanged extends ServerEvent {
  const AdminAlertsChanged();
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

/// This account's block list changed on some device; the list is read back from the server.
class BlocksChanged extends ServerEvent {
  const BlocksChanged();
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
