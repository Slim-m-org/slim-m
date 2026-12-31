// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The `Channel` wire model, split out of `models.dart` for the line budget.
library;

import 'models_attachments.dart';
import 'models_copied_mentions.dart';
import 'models_discord_link.dart';
import 'models_notification_preference.dart';
import 'text_marks.dart';

/// A text, voice or canvas channel.
class Channel {
  const Channel({
    required this.id,
    required this.name,
    required this.kind,
    required this.createdAt,
    this.topic,
    this.position = 0,
    this.isPersonalSpace = false,
    this.dmParticipantId,
    this.dmMemberIds = const [],
    this.parentMessageId,
    this.privateUnder,
    this.categoryId,
    this.permissions,
    this.slowModeSeconds = 0,
    this.joinMuted = false,
    this.callEncrypted = false,
    this.defaultNotification = NotificationPreference.everything,
    this.restricted,
    this.createsRooms = false,
    this.userLimit = 0,
    this.roomOwnerId,
    this.roomLobbyId,
    this.roomLocked = false,
    this.canvasEnabled,
    this.voiceEnabled,
    this.discordSync,
  });

  final String id;
  final String name;
  final String kind;
  final int createdAt;

  /// A one-line header shown beside the name. Null for no topic; the server
  /// never stores an empty string, so blank and absent mean the same thing.
  final String? topic;

  /// Sort key among the deployment's live, non-DM channels: lower sorts
  /// first. Deployment-wide, set by [SlimmApiChannelAdmin.reorderChannels],
  /// not a per-device preference. Defaults to 0 for a server too old to send
  /// it, which reads as "unordered" rather than a real position - the same
  /// reason a missing `topic` reads as unknown rather than "no topic".
  /// Meaningless on a DM, which never appears in [SlimmApi.listChannels].
  final int position;

  /// Whether this row is the caller's own personal space: a DM with
  /// themself. Never sent or read on the wire - the server has no such
  /// concept, and [fromJson] always defaults this to false - it is set only
  /// by `channelFromDm` (`providers/dms.dart`), the one place a caller's id
  /// is compared against the DM's other participant. [name] is cosmetic
  /// display copy and must never be used to answer this question: another
  /// member's freely chosen display name can collide with it.
  final bool isPersonalSpace;

  /// The other user in this DM, or null for a non-DM channel. Never sent or
  /// read on the wire, exactly like [isPersonalSpace] and set at the same
  /// place, so a caller that needs to know who a DM is with (blocking) can
  /// read it off the local row instead of fetching the whole `/dms` listing.
  final String? dmParticipantId;

  /// Every participant of a group DM, the caller included. Empty for a pair,
  /// a personal space and any non-DM channel. Set at the same place as
  /// [dmParticipantId] and never sent on the wire.
  final List<String> dmMemberIds;

  /// Whether this row is a group DM (decision 0095).
  bool get isGroupDm => dmMemberIds.isNotEmpty;

  /// The message this channel is a thread of, or null for an ordinary
  /// channel. A thread's `VIEW_CHANNEL`/`SEND_MESSAGES` inherit the parent
  /// message's own channel, resolved server-side rather than copied; a
  /// thread never appears in [SlimmApi.listChannels] - reach one through
  /// [SlimmApiThreads.openThread] or a message's own `threadChannelId`.
  final String? parentMessageId;

  /// The channel this one is a private thread of. Only its members see it, and
  /// unlike a thread of a message it is listed among the channels.
  final String? privateUnder;

  /// The rail section this channel is filed under, or null for
  /// uncategorised - rendered as an implicit section above every named
  /// category. Decides placement only, never behaviour: see
  /// docs/decisions/0006-channel-categories.md. Absent on a server too old
  /// to send it, which reads the same as uncategorised on this client, since
  /// there is nothing older to distinguish it from.
  final String? categoryId;

  /// The caller's effective bitmask in this channel, already resolved
  /// through thread and DM handling with any timeout subtracted - the
  /// batched sibling of [SlimmApiChannelAdmin.getChannelPermissions]. Present
  /// only on [SlimmApi.listChannels], where every row already carries
  /// VIEW_CHANNEL by construction, so unlike that dedicated route this is
  /// never masked to zero; null everywhere else this model appears, which a
  /// caller must treat as unknown rather than as zero permissions.
  final int? permissions;

  /// The minimum interval, in seconds, a non-`MANAGE_CHANNELS` member must
  /// wait between their own messages here. 0 (the default, and what a
  /// server too old to send this field reads as) means off.
  final int slowModeSeconds;

  /// Whether joining this voice channel starts with the mic off. A default a
  /// member can override, not a lock; false for a server too old to send it.
  final bool joinMuted;

  /// Whether the next call here is to be end-to-end encrypted, where the
  /// server and the Space allow it. False from an older server.
  final bool callEncrypted;

  /// What a member with no choice of their own for this channel gets;
  /// [NotificationPreference.everything] means no default, and is also what a
  /// server too old to send it reads as.
  final NotificationPreference defaultNotification;

  /// Whether `@everyone` lacks VIEW_CHANNEL here, so the channel is hidden
  /// from ordinary members. Identical for every caller, unlike
  /// [permissions]. Null on a server too old to send it, which reads the
  /// same as false - a client with nothing to say about a channel's
  /// visibility must never claim it is public.
  final bool? restricted;

  /// A voice lobby: opening it makes the caller a temporary room
  /// ([SlimmApiVoiceRooms.openVoiceRoom], decision 0065).
  final bool createsRooms;

  /// The most people a voice channel's call takes, 0 for no limit.
  final int userLimit;

  /// Set only on a temporary room: who owns it.
  final String? roomOwnerId;

  /// Set only on a temporary room: the lobby that made it.
  final String? roomLobbyId;

  /// Whether nobody new may join this temporary room.
  final bool roomLocked;

  /// Whether this channel has a board now, as the server computes it; null on
  /// a server too old to send it - read [hasCanvas], not this.
  final bool? canvasEnabled;

  /// Whether this channel has a call, as the server computes it; null on a
  /// server too old to send it - read [hostsCall], not this.
  final bool? voiceEnabled;

  /// How this channel keeps up with Discord; null where it does not.
  final DiscordLinkMode? discordSync;

  bool get isVoice => kind == 'voice';

  bool get isDm => kind == 'dm';

  /// A channel whose board is the channel itself.
  bool get isCanvasChannel => kind == 'canvas';

  /// Whether a board exists here; a thread never has one, and an older
  /// server's silence means the old rule (voice and DM have one).
  bool get hasCanvas =>
      !isThread && (canvasEnabled ?? (isVoice || isDm || isCanvasChannel));

  /// Whether a channel call runs here; a DM keeps its own call path.
  bool get hostsCall => !isThread && !isDm && (voiceEnabled ?? isVoice);

  bool get isRoom => roomOwnerId != null;

  /// Whether this row is a thread rather than an ordinary channel - see
  /// [parentMessageId].
  bool get isThread => parentMessageId != null;

  factory Channel.fromJson(Map<String, dynamic> json) => Channel(
        id: json['id'] as String,
        name: capCombiningMarks(json['name'] as String),
        kind: json['kind'] as String,
        createdAt: json['created_at'] as int,
        topic: switch (json['topic']) {
          final String topic => capCombiningMarks(topic),
          _ => null,
        },
        position: json['position'] as int? ?? 0,
        parentMessageId: json['parent_message_id'] as String?,
        privateUnder: json['private_under'] as String?,
        categoryId: json['category_id'] as String?,
        permissions: json['permissions'] as int?,
        slowModeSeconds: json['slow_mode_seconds'] as int? ?? 0,
        joinMuted: json['join_muted'] as bool? ?? false,
        callEncrypted: json['call_encrypted'] as bool? ?? false,
        defaultNotification: NotificationPreference.parse(
          json['default_notification'] as String? ?? 'everything',
        ),
        restricted: json['restricted'] as bool?,
        createsRooms: json['creates_rooms'] as bool? ?? false,
        userLimit: json['user_limit'] as int? ?? 0,
        roomOwnerId: json['room_owner_id'] as String?,
        roomLobbyId: json['room_lobby_id'] as String?,
        roomLocked: json['room_locked'] as bool? ?? false,
        canvasEnabled: json['canvas_enabled'] as bool?,
        voiceEnabled: json['voice_enabled'] as bool?,
        discordSync: DiscordLinkMode.parse(json['discord_sync']),
      );
}

/// A rail section a channel of any kind may be filed under, nesting two
/// levels deep - see docs/decisions/0006-channel-categories.md and 0120.
class ChannelCategory {
  const ChannelCategory({
    required this.id,
    required this.name,
    required this.position,
    required this.createdAt,
    this.parentId,
    this.serverNests = false,
    this.manageable,
    this.fileable,
  });

  final String id;
  final String name;

  /// False when the caller is listed only as the heading over a sub-category,
  /// so it is not theirs to rename, move or delete; null where the server sent none.
  final bool? manageable;

  /// False when the caller may not file a channel or sub-category under it; null where the server sent none.
  final bool? fileable;

  /// Sort key among its siblings, lower first: the top-level categories, or
  /// one parent's sub-categories.
  final int position;
  final int createdAt;

  /// The top-level category this one sits in, or null for a top-level one.
  final String? parentId;

  /// False when the server predates nested categories and sent no
  /// `parent_id` at all, so it must not be asked for a sub-category.
  final bool serverNests;

  factory ChannelCategory.fromJson(Map<String, dynamic> json) =>
      ChannelCategory(
        id: json['id'] as String,
        name: capCombiningMarks(json['name'] as String),
        position: json['position'] as int,
        createdAt: json['created_at'] as int,
        parentId: json['parent_id'] as String?,
        serverNests: json.containsKey('parent_id'),
        manageable: json['manageable'] as bool?,
        fileable: json['fileable'] as bool?,
      );
}

/// What [SlimmApiThreads.getThreadParent] answers: the channel and message a
/// thread hangs off, or all-null together if the given id is not a thread the
/// caller can see - see that method's own doc comment for the masking rule.
class ThreadParent {
  const ThreadParent({
    this.parentChannelId,
    this.parentChannelName,
    this.parentMessageId,
    this.parentContent,
    this.parentDeleted = false,
    this.parentAuthorId,
    this.parentAuthorDisplayName,
    this.parentAttachments = const [],
    this.parentCreatedAt,
    this.copiedMentions = const [],
  });

  final String? parentChannelId;
  final String? parentChannelName;
  final String? parentMessageId;

  /// The parent message's current text, joined server-side at read time.
  /// Null exactly when [parentDeleted] is true.
  final String? parentContent;

  /// True once the parent message itself has been soft-deleted. A thread
  /// stays open even after its parent is gone, so this is independent of
  /// whether [parentChannelId] and friends resolved at all.
  final bool parentDeleted;

  /// Null once the parent's author account is anonymized.
  final String? parentAuthorId;
  final String? parentAuthorDisplayName;

  /// The parent message's attachments; empty for a deleted parent.
  final List<Attachment> parentAttachments;

  /// When the server stored the parent, in epoch milliseconds; null for a deleted parent or an older server.
  final int? parentCreatedAt;

  /// Whom [parentContent] means where it names people, for one copied from elsewhere.
  final List<CopiedMention> copiedMentions;

  bool get isThread => parentChannelId != null;

  factory ThreadParent.fromJson(Map<String, dynamic> json) => ThreadParent(
        parentChannelId: json['parent_channel_id'] as String?,
        parentChannelName: json['parent_channel_name'] as String?,
        parentMessageId: json['parent_message_id'] as String?,
        parentContent: json['parent_content'] as String?,
        parentDeleted: json['parent_deleted'] as bool? ?? false,
        parentAuthorId: json['parent_author_id'] as String?,
        parentAuthorDisplayName: capOptionalMarks(
          json['parent_author_display_name'] as String?,
        ),
        parentAttachments: [
          for (final raw in json['parent_attachments'] as List<dynamic>? ?? [])
            Attachment.fromJson(raw as Map<String, dynamic>),
        ],
        parentCreatedAt: (json['parent_created_at'] as num?)?.toInt(),
        copiedMentions: CopiedMention.listFrom(json['copied_mentions']),
      );
}

/// One row of [SlimmApiThreads.listThreads]: a thread's own channel id, the
/// parent message it hangs off (flattened rather than referenced, so a
/// listing needs no per-row follow-up fetch), and how busy and how read it
/// is.
class ThreadListItem {
  const ThreadListItem({
    required this.id,
    required this.parentMessageId,
    required this.parentContent,
    required this.parentAuthorId,
    required this.parentAuthorDisplayName,
    required this.createdAt,
    required this.replyCount,
    required this.lastReplyAt,
    required this.unreadCount,
    this.copiedMentions = const [],
  });

  /// The thread's own channel id. Open (or reuse) it with
  /// [SlimmApiThreads.openThread].
  final String id;
  final String parentMessageId;

  /// The parent message's current text, joined server-side at read time -
  /// not a snapshot frozen at whenever the thread opened.
  final String parentContent;

  /// Null once the parent's author account is anonymized.
  final String? parentAuthorId;
  final String? parentAuthorDisplayName;
  final int createdAt;

  /// Undeleted replies in this thread. Can be 0.
  final int replyCount;

  /// When the newest undeleted reply was sent, or null when [replyCount] is 0.
  final int? lastReplyAt;

  /// How many of this thread's live messages the caller has not yet read -
  /// the same read-tracking every channel already carries, surfaced here.
  final int unreadCount;

  /// Whom [parentContent] means where it names people, for one copied from elsewhere.
  final List<CopiedMention> copiedMentions;

  bool get isUnread => unreadCount > 0;

  factory ThreadListItem.fromJson(Map<String, dynamic> json) => ThreadListItem(
        id: json['id'] as String,
        parentMessageId: json['parent_message_id'] as String,
        parentContent: json['parent_content'] as String,
        parentAuthorId: json['parent_author_id'] as String?,
        parentAuthorDisplayName: capOptionalMarks(
          json['parent_author_display_name'] as String?,
        ),
        createdAt: json['created_at'] as int,
        replyCount: json['reply_count'] as int,
        lastReplyAt: json['last_reply_at'] as int?,
        unreadCount: json['unread_count'] as int,
        copiedMentions: CopiedMention.listFrom(json['copied_mentions']),
      );
}

/// How a thread stands, from [SlimmApiThreads.getThreadLock].
class ThreadLock {
  const ThreadLock({
    required this.locked,
    this.invitable,
    this.mayInvite = false,
  });

  /// Only holders of MANAGE_CHANNELS write in it.
  final bool locked;

  /// Whether everybody in it may bring in others; null for one that is not private.
  final bool? invitable;

  /// Whether you may bring in others; false from a server that does not say.
  final bool mayInvite;

  factory ThreadLock.fromJson(Map<String, dynamic> json) => ThreadLock(
        locked: json['locked'] as bool,
        invitable: json['invitable'] as bool?,
        mayInvite: json['may_invite'] == true,
      );
}

/// Somebody in a thread, from [SlimmApiThreads.listThreadMembers].
class ThreadMember {
  const ThreadMember({required this.userId, required this.joinedAt});

  final String userId;

  /// When they came in or first wrote, in epoch milliseconds.
  final int joinedAt;

  factory ThreadMember.fromJson(Map<String, dynamic> json) => ThreadMember(
        userId: json['user_id'] as String,
        joinedAt: json['joined_at'] as int,
      );
}

/// One rail section's ordered contents, as a drag produces: the category it
/// names (null for the implicit uncategorised section) and every channel now
/// filed under it, in display order. The request shape
/// [SlimmApiChannelAdmin.reorderChannels] sends.
class ChannelOrderGroup {
  const ChannelOrderGroup({required this.categoryId, required this.channelIds});

  final String? categoryId;
  final List<String> channelIds;

  Map<String, dynamic> toJson() => {
        'category_id': categoryId,
        'channel_ids': channelIds,
      };
}

/// One sibling group in display order, the top level when [parentId] is null;
/// the request shape [SlimmApiChannelAdmin.reorderCategories] sends.
class CategoryOrderGroup {
  const CategoryOrderGroup({required this.parentId, required this.categoryIds});

  final String? parentId;
  final List<String> categoryIds;

  Map<String, dynamic> toJson() => {
        'parent_id': parentId,
        'category_ids': categoryIds,
      };
}
