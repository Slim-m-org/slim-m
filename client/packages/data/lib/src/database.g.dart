// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'database.dart';

// ignore_for_file: type=lint
class $ChannelsTable extends Channels with TableInfo<$ChannelsTable, Channel> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ChannelsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
      'id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
      'name', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
      'kind', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _createdAtMeta =
      const VerificationMeta('createdAt');
  @override
  late final GeneratedColumn<int> createdAt = GeneratedColumn<int>(
      'created_at', aliasedName, false,
      type: DriftSqlType.int, requiredDuringInsert: true);
  static const VerificationMeta _topicMeta = const VerificationMeta('topic');
  @override
  late final GeneratedColumn<String> topic = GeneratedColumn<String>(
      'topic', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _cursorMeta = const VerificationMeta('cursor');
  @override
  late final GeneratedColumn<int> cursor = GeneratedColumn<int>(
      'cursor', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _liveSeqMeta =
      const VerificationMeta('liveSeq');
  @override
  late final GeneratedColumn<int> liveSeq = GeneratedColumn<int>(
      'live_seq', aliasedName, true,
      type: DriftSqlType.int, requiredDuringInsert: false);
  static const VerificationMeta _lastReadSeqMeta =
      const VerificationMeta('lastReadSeq');
  @override
  late final GeneratedColumn<int> lastReadSeq = GeneratedColumn<int>(
      'last_read_seq', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _mentionedSeqMeta =
      const VerificationMeta('mentionedSeq');
  @override
  late final GeneratedColumn<int> mentionedSeq = GeneratedColumn<int>(
      'mentioned_seq', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _manuallyUnreadMeta =
      const VerificationMeta('manuallyUnread');
  @override
  late final GeneratedColumn<bool> manuallyUnread = GeneratedColumn<bool>(
      'manually_unread', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("manually_unread" IN (0, 1))'));
  static const VerificationMeta _isPersonalSpaceMeta =
      const VerificationMeta('isPersonalSpace');
  @override
  late final GeneratedColumn<bool> isPersonalSpace = GeneratedColumn<bool>(
      'is_personal_space', aliasedName, false,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("is_personal_space" IN (0, 1))'),
      defaultValue: const Constant(false));
  static const VerificationMeta _dmParticipantIdMeta =
      const VerificationMeta('dmParticipantId');
  @override
  late final GeneratedColumn<String> dmParticipantId = GeneratedColumn<String>(
      'dm_participant_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _dmMemberIdsMeta =
      const VerificationMeta('dmMemberIds');
  @override
  late final GeneratedColumn<String> dmMemberIds = GeneratedColumn<String>(
      'dm_member_ids', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _positionMeta =
      const VerificationMeta('position');
  @override
  late final GeneratedColumn<int> position = GeneratedColumn<int>(
      'position', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _opCursorMeta =
      const VerificationMeta('opCursor');
  @override
  late final GeneratedColumn<int> opCursor = GeneratedColumn<int>(
      'op_cursor', aliasedName, true,
      type: DriftSqlType.int, requiredDuringInsert: false);
  static const VerificationMeta _parentMessageIdMeta =
      const VerificationMeta('parentMessageId');
  @override
  late final GeneratedColumn<String> parentMessageId = GeneratedColumn<String>(
      'parent_message_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _privateUnderMeta =
      const VerificationMeta('privateUnder');
  @override
  late final GeneratedColumn<String> privateUnder = GeneratedColumn<String>(
      'private_under', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _categoryIdMeta =
      const VerificationMeta('categoryId');
  @override
  late final GeneratedColumn<String> categoryId = GeneratedColumn<String>(
      'category_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _slowModeSecondsMeta =
      const VerificationMeta('slowModeSeconds');
  @override
  late final GeneratedColumn<int> slowModeSeconds = GeneratedColumn<int>(
      'slow_mode_seconds', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _joinMutedMeta =
      const VerificationMeta('joinMuted');
  @override
  late final GeneratedColumn<bool> joinMuted = GeneratedColumn<bool>(
      'join_muted', aliasedName, false,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('CHECK ("join_muted" IN (0, 1))'),
      defaultValue: const Constant(false));
  static const VerificationMeta _defaultNotificationMeta =
      const VerificationMeta('defaultNotification');
  @override
  late final GeneratedColumn<String> defaultNotification =
      GeneratedColumn<String>('default_notification', aliasedName, true,
          type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _createsRoomsMeta =
      const VerificationMeta('createsRooms');
  @override
  late final GeneratedColumn<bool> createsRooms = GeneratedColumn<bool>(
      'creates_rooms', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("creates_rooms" IN (0, 1))'));
  static const VerificationMeta _canvasEnabledMeta =
      const VerificationMeta('canvasEnabled');
  @override
  late final GeneratedColumn<bool> canvasEnabled = GeneratedColumn<bool>(
      'canvas_enabled', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("canvas_enabled" IN (0, 1))'));
  static const VerificationMeta _voiceEnabledMeta =
      const VerificationMeta('voiceEnabled');
  @override
  late final GeneratedColumn<bool> voiceEnabled = GeneratedColumn<bool>(
      'voice_enabled', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("voice_enabled" IN (0, 1))'));
  static const VerificationMeta _userLimitMeta =
      const VerificationMeta('userLimit');
  @override
  late final GeneratedColumn<int> userLimit = GeneratedColumn<int>(
      'user_limit', aliasedName, true,
      type: DriftSqlType.int, requiredDuringInsert: false);
  static const VerificationMeta _roomOwnerIdMeta =
      const VerificationMeta('roomOwnerId');
  @override
  late final GeneratedColumn<String> roomOwnerId = GeneratedColumn<String>(
      'room_owner_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _roomLobbyIdMeta =
      const VerificationMeta('roomLobbyId');
  @override
  late final GeneratedColumn<String> roomLobbyId = GeneratedColumn<String>(
      'room_lobby_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _roomLockedMeta =
      const VerificationMeta('roomLocked');
  @override
  late final GeneratedColumn<bool> roomLocked = GeneratedColumn<bool>(
      'room_locked', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("room_locked" IN (0, 1))'));
  static const VerificationMeta _restrictedMeta =
      const VerificationMeta('restricted');
  @override
  late final GeneratedColumn<bool> restricted = GeneratedColumn<bool>(
      'restricted', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('CHECK ("restricted" IN (0, 1))'));
  @override
  late final GeneratedColumnWithTypeConverter<DiscordLinkMode?, String>
      discordSync = GeneratedColumn<String>('discord_sync', aliasedName, true,
              type: DriftSqlType.string, requiredDuringInsert: false)
          .withConverter<DiscordLinkMode?>(
              $ChannelsTable.$converterdiscordSyncn);
  @override
  List<GeneratedColumn> get $columns => [
        id,
        name,
        kind,
        createdAt,
        topic,
        cursor,
        liveSeq,
        lastReadSeq,
        mentionedSeq,
        manuallyUnread,
        isPersonalSpace,
        dmParticipantId,
        dmMemberIds,
        position,
        opCursor,
        parentMessageId,
        privateUnder,
        categoryId,
        slowModeSeconds,
        joinMuted,
        defaultNotification,
        createsRooms,
        canvasEnabled,
        voiceEnabled,
        userLimit,
        roomOwnerId,
        roomLobbyId,
        roomLocked,
        restricted,
        discordSync
      ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'channels';
  @override
  VerificationContext validateIntegrity(Insertable<Channel> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
          _nameMeta, name.isAcceptableOrUnknown(data['name']!, _nameMeta));
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('kind')) {
      context.handle(
          _kindMeta, kind.isAcceptableOrUnknown(data['kind']!, _kindMeta));
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('created_at')) {
      context.handle(_createdAtMeta,
          createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta));
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('topic')) {
      context.handle(
          _topicMeta, topic.isAcceptableOrUnknown(data['topic']!, _topicMeta));
    }
    if (data.containsKey('cursor')) {
      context.handle(_cursorMeta,
          cursor.isAcceptableOrUnknown(data['cursor']!, _cursorMeta));
    }
    if (data.containsKey('live_seq')) {
      context.handle(_liveSeqMeta,
          liveSeq.isAcceptableOrUnknown(data['live_seq']!, _liveSeqMeta));
    }
    if (data.containsKey('last_read_seq')) {
      context.handle(
          _lastReadSeqMeta,
          lastReadSeq.isAcceptableOrUnknown(
              data['last_read_seq']!, _lastReadSeqMeta));
    }
    if (data.containsKey('mentioned_seq')) {
      context.handle(
          _mentionedSeqMeta,
          mentionedSeq.isAcceptableOrUnknown(
              data['mentioned_seq']!, _mentionedSeqMeta));
    }
    if (data.containsKey('manually_unread')) {
      context.handle(
          _manuallyUnreadMeta,
          manuallyUnread.isAcceptableOrUnknown(
              data['manually_unread']!, _manuallyUnreadMeta));
    }
    if (data.containsKey('is_personal_space')) {
      context.handle(
          _isPersonalSpaceMeta,
          isPersonalSpace.isAcceptableOrUnknown(
              data['is_personal_space']!, _isPersonalSpaceMeta));
    }
    if (data.containsKey('dm_participant_id')) {
      context.handle(
          _dmParticipantIdMeta,
          dmParticipantId.isAcceptableOrUnknown(
              data['dm_participant_id']!, _dmParticipantIdMeta));
    }
    if (data.containsKey('dm_member_ids')) {
      context.handle(
          _dmMemberIdsMeta,
          dmMemberIds.isAcceptableOrUnknown(
              data['dm_member_ids']!, _dmMemberIdsMeta));
    }
    if (data.containsKey('position')) {
      context.handle(_positionMeta,
          position.isAcceptableOrUnknown(data['position']!, _positionMeta));
    }
    if (data.containsKey('op_cursor')) {
      context.handle(_opCursorMeta,
          opCursor.isAcceptableOrUnknown(data['op_cursor']!, _opCursorMeta));
    }
    if (data.containsKey('parent_message_id')) {
      context.handle(
          _parentMessageIdMeta,
          parentMessageId.isAcceptableOrUnknown(
              data['parent_message_id']!, _parentMessageIdMeta));
    }
    if (data.containsKey('private_under')) {
      context.handle(
          _privateUnderMeta,
          privateUnder.isAcceptableOrUnknown(
              data['private_under']!, _privateUnderMeta));
    }
    if (data.containsKey('category_id')) {
      context.handle(
          _categoryIdMeta,
          categoryId.isAcceptableOrUnknown(
              data['category_id']!, _categoryIdMeta));
    }
    if (data.containsKey('slow_mode_seconds')) {
      context.handle(
          _slowModeSecondsMeta,
          slowModeSeconds.isAcceptableOrUnknown(
              data['slow_mode_seconds']!, _slowModeSecondsMeta));
    }
    if (data.containsKey('join_muted')) {
      context.handle(_joinMutedMeta,
          joinMuted.isAcceptableOrUnknown(data['join_muted']!, _joinMutedMeta));
    }
    if (data.containsKey('default_notification')) {
      context.handle(
          _defaultNotificationMeta,
          defaultNotification.isAcceptableOrUnknown(
              data['default_notification']!, _defaultNotificationMeta));
    }
    if (data.containsKey('creates_rooms')) {
      context.handle(
          _createsRoomsMeta,
          createsRooms.isAcceptableOrUnknown(
              data['creates_rooms']!, _createsRoomsMeta));
    }
    if (data.containsKey('canvas_enabled')) {
      context.handle(
          _canvasEnabledMeta,
          canvasEnabled.isAcceptableOrUnknown(
              data['canvas_enabled']!, _canvasEnabledMeta));
    }
    if (data.containsKey('voice_enabled')) {
      context.handle(
          _voiceEnabledMeta,
          voiceEnabled.isAcceptableOrUnknown(
              data['voice_enabled']!, _voiceEnabledMeta));
    }
    if (data.containsKey('user_limit')) {
      context.handle(_userLimitMeta,
          userLimit.isAcceptableOrUnknown(data['user_limit']!, _userLimitMeta));
    }
    if (data.containsKey('room_owner_id')) {
      context.handle(
          _roomOwnerIdMeta,
          roomOwnerId.isAcceptableOrUnknown(
              data['room_owner_id']!, _roomOwnerIdMeta));
    }
    if (data.containsKey('room_lobby_id')) {
      context.handle(
          _roomLobbyIdMeta,
          roomLobbyId.isAcceptableOrUnknown(
              data['room_lobby_id']!, _roomLobbyIdMeta));
    }
    if (data.containsKey('room_locked')) {
      context.handle(
          _roomLockedMeta,
          roomLocked.isAcceptableOrUnknown(
              data['room_locked']!, _roomLockedMeta));
    }
    if (data.containsKey('restricted')) {
      context.handle(
          _restrictedMeta,
          restricted.isAcceptableOrUnknown(
              data['restricted']!, _restrictedMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  Channel map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return Channel(
      id: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}id'])!,
      name: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}name'])!,
      kind: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}kind'])!,
      createdAt: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}created_at'])!,
      topic: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}topic']),
      cursor: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}cursor'])!,
      liveSeq: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}live_seq']),
      lastReadSeq: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}last_read_seq'])!,
      mentionedSeq: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}mentioned_seq'])!,
      manuallyUnread: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}manually_unread']),
      isPersonalSpace: attachedDatabase.typeMapping.read(
          DriftSqlType.bool, data['${effectivePrefix}is_personal_space'])!,
      dmParticipantId: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}dm_participant_id']),
      dmMemberIds: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}dm_member_ids']),
      position: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}position'])!,
      opCursor: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}op_cursor']),
      parentMessageId: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}parent_message_id']),
      privateUnder: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}private_under']),
      categoryId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}category_id']),
      slowModeSeconds: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}slow_mode_seconds'])!,
      joinMuted: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}join_muted'])!,
      defaultNotification: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}default_notification']),
      createsRooms: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}creates_rooms']),
      canvasEnabled: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}canvas_enabled']),
      voiceEnabled: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}voice_enabled']),
      userLimit: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}user_limit']),
      roomOwnerId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}room_owner_id']),
      roomLobbyId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}room_lobby_id']),
      roomLocked: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}room_locked']),
      restricted: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}restricted']),
      discordSync: $ChannelsTable.$converterdiscordSyncn.fromSql(
          attachedDatabase.typeMapping.read(
              DriftSqlType.string, data['${effectivePrefix}discord_sync'])),
    );
  }

  @override
  $ChannelsTable createAlias(String alias) {
    return $ChannelsTable(attachedDatabase, alias);
  }

  static JsonTypeConverter2<DiscordLinkMode, String, String>
      $converterdiscordSync =
      const EnumNameConverter<DiscordLinkMode>(DiscordLinkMode.values);
  static JsonTypeConverter2<DiscordLinkMode?, String?, String?>
      $converterdiscordSyncn =
      JsonTypeConverter2.asNullable($converterdiscordSync);
}

class Channel extends DataClass implements Insertable<Channel> {
  final String id;
  final String name;
  final String kind;
  final int createdAt;

  /// A one-line header shown beside the name. Null for no topic.
  final String? topic;

  /// The highest `seq` this client holds for the channel: the sync cursor.
  final int cursor;

  /// The highest `seq` among this channel's messages still standing here, which unlike [cursor] falls back when that message is deleted.
  /// Null on a row written before it was tracked; read it through `standingSeq`.
  final int? liveSeq;

  /// How far the user has read, mirrored from the server.
  final int lastReadSeq;

  /// The highest `seq` of a message in this channel that mentioned the
  /// caller: advanced by [MessageStore.applyMessage] whenever an applied
  /// `api.Message` carries `mentionsMe`, and walked back to the newest mention
  /// still held when that message is deleted. `mentionedSeq > lastReadSeq` is
  /// the rail's unread-mention flag, beside `standingSeq > lastReadSeq` for the
  /// plain dot - see `rail_channel.dart`.
  final int mentionedSeq;

  /// The reader asked to see this channel as unread even though they have
  /// read it, mirrored from the server's own flag. Kept beside
  /// [lastReadSeq] rather than folded into it because the marker is
  /// monotonic on purpose: rewinding it to fake an unread would break the
  /// guarantee that a late mark cannot un-read a channel. See the rail's
  /// `unread` in `rail_channel.dart`, which is the OR of the two.
  /// Nullable for the same reason [restricted] is: an existing row, and a
  /// server too old to report the flag, both read as null, and null renders
  /// the same as false. Nothing here claims somebody marked a channel unread
  /// when this client cannot vouch for it.
  final bool? manuallyUnread;

  /// Whether this is the caller's own personal space, set only by
  /// `channelFromDm` from `dm.user.id == selfId` - never from `name`, which
  /// is a display string another member's own display name can collide with.
  final bool isPersonalSpace;

  /// The other user in this DM, set only by `channelFromDm`. Null for a
  /// non-DM channel, and for a DM row cached before this column existed
  /// until the next channel refresh replaces it.
  final String? dmParticipantId;

  /// Every participant id of a group DM, comma-joined, the caller included.
  /// Null for a pair and for any non-DM channel; set only by `channelFromDm`.
  final String? dmMemberIds;

  /// Sort key among the deployment's live, non-DM channels: lower sorts
  /// first, mirroring the server's `channels.position`. Deployment-wide, set
  /// by a manager's drag, not a per-device preference. Meaningless for a DM,
  /// which is never reordered by it.
  final int position;

  /// The highest message-op `seq` this client has applied for the channel.
  ///
  /// Nullable, and the nullability is the whole mechanism: null means "I hold
  /// no op cursor, adopt whatever head the next response reports", and there
  /// is no in-band integer that could mean that. Zero means "I am caught up
  /// with a stream that has never had an op", which is a different claim.
  /// A reset clears it back to null rather than lowering it to zero, or the
  /// client asks from 0 forever against a server that has swept.
  final int? opCursor;

  /// The message this channel is a thread of, or null for an ordinary
  /// channel. Set only by [MessageStore.upsertChannels]'s callers when they
  /// already hold an `api.Channel` carrying it - see
  /// `providers/threads.dart`. Never used to derive [kind] or overwrites;
  /// it exists locally only so a thread row can be told apart from an
  /// ordinary one when deciding what the rail shows and what a full channel
  /// refresh may prune.
  final String? parentMessageId;

  /// The channel this one is a private thread of, or null for any other. Such
  /// a thread is listed and drawn like a channel, yet follows that one's
  /// notification settings and concerns only those who are in it.
  final String? privateUnder;

  /// The rail section this channel is filed under, or null for
  /// uncategorised. Decides placement only, mirroring the server's
  /// `channels.category_id` - see docs/decisions/0006-channel-categories.md.
  /// Not a foreign key here: [ChannelCategories] is replaced on its own path
  /// ([MessageStore.replaceCategories]), never joined against this table for
  /// referential integrity, the same reason `dmParticipantId` names a user
  /// id with no local `Users` table to reference.
  final String? categoryId;

  /// The minimum interval, in seconds, a non-`MANAGE_CHANNELS` member must
  /// wait between their own messages here, mirroring the server's
  /// `channels.slow_mode_seconds`. 0 means off, and is also what every
  /// existing row defaults to on upgrade until the next channel refresh
  /// fills in the real value.
  final int slowModeSeconds;

  /// `channels.join_muted`: joining this voice channel starts with the mic
  /// off. False for every existing row until the next channel refresh.
  final bool joinMuted;

  /// `channels.default_notification`: what a member with no choice of their
  /// own gets here. Null reads as 'everything', as for every row until the
  /// next channel refresh.
  final String? defaultNotification;

  /// Temporary voice rooms (decision 0065), nullable so an existing row and
  /// a row built in code read as "not a lobby, no limit, not a room".
  final bool? createsRooms;

  /// Whether this channel has a board and a call, as the server computed
  /// them. Null for an older server, which reads as the old kind rule.
  final bool? canvasEnabled;
  final bool? voiceEnabled;
  final int? userLimit;
  final String? roomOwnerId;
  final String? roomLobbyId;
  final bool? roomLocked;

  /// Whether `@everyone` lacks VIEW_CHANNEL here, mirroring the server's
  /// `channels.restricted` - null for a server too old to send it, which
  /// reads the same as false: nothing here claims a channel is public that
  /// this client cannot actually vouch for.
  final bool? restricted;

  /// How the channel keeps up with Discord; null where it does not.
  final DiscordLinkMode? discordSync;
  const Channel(
      {required this.id,
      required this.name,
      required this.kind,
      required this.createdAt,
      this.topic,
      required this.cursor,
      this.liveSeq,
      required this.lastReadSeq,
      required this.mentionedSeq,
      this.manuallyUnread,
      required this.isPersonalSpace,
      this.dmParticipantId,
      this.dmMemberIds,
      required this.position,
      this.opCursor,
      this.parentMessageId,
      this.privateUnder,
      this.categoryId,
      required this.slowModeSeconds,
      required this.joinMuted,
      this.defaultNotification,
      this.createsRooms,
      this.canvasEnabled,
      this.voiceEnabled,
      this.userLimit,
      this.roomOwnerId,
      this.roomLobbyId,
      this.roomLocked,
      this.restricted,
      this.discordSync});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['name'] = Variable<String>(name);
    map['kind'] = Variable<String>(kind);
    map['created_at'] = Variable<int>(createdAt);
    if (!nullToAbsent || topic != null) {
      map['topic'] = Variable<String>(topic);
    }
    map['cursor'] = Variable<int>(cursor);
    if (!nullToAbsent || liveSeq != null) {
      map['live_seq'] = Variable<int>(liveSeq);
    }
    map['last_read_seq'] = Variable<int>(lastReadSeq);
    map['mentioned_seq'] = Variable<int>(mentionedSeq);
    if (!nullToAbsent || manuallyUnread != null) {
      map['manually_unread'] = Variable<bool>(manuallyUnread);
    }
    map['is_personal_space'] = Variable<bool>(isPersonalSpace);
    if (!nullToAbsent || dmParticipantId != null) {
      map['dm_participant_id'] = Variable<String>(dmParticipantId);
    }
    if (!nullToAbsent || dmMemberIds != null) {
      map['dm_member_ids'] = Variable<String>(dmMemberIds);
    }
    map['position'] = Variable<int>(position);
    if (!nullToAbsent || opCursor != null) {
      map['op_cursor'] = Variable<int>(opCursor);
    }
    if (!nullToAbsent || parentMessageId != null) {
      map['parent_message_id'] = Variable<String>(parentMessageId);
    }
    if (!nullToAbsent || privateUnder != null) {
      map['private_under'] = Variable<String>(privateUnder);
    }
    if (!nullToAbsent || categoryId != null) {
      map['category_id'] = Variable<String>(categoryId);
    }
    map['slow_mode_seconds'] = Variable<int>(slowModeSeconds);
    map['join_muted'] = Variable<bool>(joinMuted);
    if (!nullToAbsent || defaultNotification != null) {
      map['default_notification'] = Variable<String>(defaultNotification);
    }
    if (!nullToAbsent || createsRooms != null) {
      map['creates_rooms'] = Variable<bool>(createsRooms);
    }
    if (!nullToAbsent || canvasEnabled != null) {
      map['canvas_enabled'] = Variable<bool>(canvasEnabled);
    }
    if (!nullToAbsent || voiceEnabled != null) {
      map['voice_enabled'] = Variable<bool>(voiceEnabled);
    }
    if (!nullToAbsent || userLimit != null) {
      map['user_limit'] = Variable<int>(userLimit);
    }
    if (!nullToAbsent || roomOwnerId != null) {
      map['room_owner_id'] = Variable<String>(roomOwnerId);
    }
    if (!nullToAbsent || roomLobbyId != null) {
      map['room_lobby_id'] = Variable<String>(roomLobbyId);
    }
    if (!nullToAbsent || roomLocked != null) {
      map['room_locked'] = Variable<bool>(roomLocked);
    }
    if (!nullToAbsent || restricted != null) {
      map['restricted'] = Variable<bool>(restricted);
    }
    if (!nullToAbsent || discordSync != null) {
      map['discord_sync'] = Variable<String>(
          $ChannelsTable.$converterdiscordSyncn.toSql(discordSync));
    }
    return map;
  }

  ChannelsCompanion toCompanion(bool nullToAbsent) {
    return ChannelsCompanion(
      id: Value(id),
      name: Value(name),
      kind: Value(kind),
      createdAt: Value(createdAt),
      topic:
          topic == null && nullToAbsent ? const Value.absent() : Value(topic),
      cursor: Value(cursor),
      liveSeq: liveSeq == null && nullToAbsent
          ? const Value.absent()
          : Value(liveSeq),
      lastReadSeq: Value(lastReadSeq),
      mentionedSeq: Value(mentionedSeq),
      manuallyUnread: manuallyUnread == null && nullToAbsent
          ? const Value.absent()
          : Value(manuallyUnread),
      isPersonalSpace: Value(isPersonalSpace),
      dmParticipantId: dmParticipantId == null && nullToAbsent
          ? const Value.absent()
          : Value(dmParticipantId),
      dmMemberIds: dmMemberIds == null && nullToAbsent
          ? const Value.absent()
          : Value(dmMemberIds),
      position: Value(position),
      opCursor: opCursor == null && nullToAbsent
          ? const Value.absent()
          : Value(opCursor),
      parentMessageId: parentMessageId == null && nullToAbsent
          ? const Value.absent()
          : Value(parentMessageId),
      privateUnder: privateUnder == null && nullToAbsent
          ? const Value.absent()
          : Value(privateUnder),
      categoryId: categoryId == null && nullToAbsent
          ? const Value.absent()
          : Value(categoryId),
      slowModeSeconds: Value(slowModeSeconds),
      joinMuted: Value(joinMuted),
      defaultNotification: defaultNotification == null && nullToAbsent
          ? const Value.absent()
          : Value(defaultNotification),
      createsRooms: createsRooms == null && nullToAbsent
          ? const Value.absent()
          : Value(createsRooms),
      canvasEnabled: canvasEnabled == null && nullToAbsent
          ? const Value.absent()
          : Value(canvasEnabled),
      voiceEnabled: voiceEnabled == null && nullToAbsent
          ? const Value.absent()
          : Value(voiceEnabled),
      userLimit: userLimit == null && nullToAbsent
          ? const Value.absent()
          : Value(userLimit),
      roomOwnerId: roomOwnerId == null && nullToAbsent
          ? const Value.absent()
          : Value(roomOwnerId),
      roomLobbyId: roomLobbyId == null && nullToAbsent
          ? const Value.absent()
          : Value(roomLobbyId),
      roomLocked: roomLocked == null && nullToAbsent
          ? const Value.absent()
          : Value(roomLocked),
      restricted: restricted == null && nullToAbsent
          ? const Value.absent()
          : Value(restricted),
      discordSync: discordSync == null && nullToAbsent
          ? const Value.absent()
          : Value(discordSync),
    );
  }

  factory Channel.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return Channel(
      id: serializer.fromJson<String>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      kind: serializer.fromJson<String>(json['kind']),
      createdAt: serializer.fromJson<int>(json['createdAt']),
      topic: serializer.fromJson<String?>(json['topic']),
      cursor: serializer.fromJson<int>(json['cursor']),
      liveSeq: serializer.fromJson<int?>(json['liveSeq']),
      lastReadSeq: serializer.fromJson<int>(json['lastReadSeq']),
      mentionedSeq: serializer.fromJson<int>(json['mentionedSeq']),
      manuallyUnread: serializer.fromJson<bool?>(json['manuallyUnread']),
      isPersonalSpace: serializer.fromJson<bool>(json['isPersonalSpace']),
      dmParticipantId: serializer.fromJson<String?>(json['dmParticipantId']),
      dmMemberIds: serializer.fromJson<String?>(json['dmMemberIds']),
      position: serializer.fromJson<int>(json['position']),
      opCursor: serializer.fromJson<int?>(json['opCursor']),
      parentMessageId: serializer.fromJson<String?>(json['parentMessageId']),
      privateUnder: serializer.fromJson<String?>(json['privateUnder']),
      categoryId: serializer.fromJson<String?>(json['categoryId']),
      slowModeSeconds: serializer.fromJson<int>(json['slowModeSeconds']),
      joinMuted: serializer.fromJson<bool>(json['joinMuted']),
      defaultNotification:
          serializer.fromJson<String?>(json['defaultNotification']),
      createsRooms: serializer.fromJson<bool?>(json['createsRooms']),
      canvasEnabled: serializer.fromJson<bool?>(json['canvasEnabled']),
      voiceEnabled: serializer.fromJson<bool?>(json['voiceEnabled']),
      userLimit: serializer.fromJson<int?>(json['userLimit']),
      roomOwnerId: serializer.fromJson<String?>(json['roomOwnerId']),
      roomLobbyId: serializer.fromJson<String?>(json['roomLobbyId']),
      roomLocked: serializer.fromJson<bool?>(json['roomLocked']),
      restricted: serializer.fromJson<bool?>(json['restricted']),
      discordSync: $ChannelsTable.$converterdiscordSyncn
          .fromJson(serializer.fromJson<String?>(json['discordSync'])),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'name': serializer.toJson<String>(name),
      'kind': serializer.toJson<String>(kind),
      'createdAt': serializer.toJson<int>(createdAt),
      'topic': serializer.toJson<String?>(topic),
      'cursor': serializer.toJson<int>(cursor),
      'liveSeq': serializer.toJson<int?>(liveSeq),
      'lastReadSeq': serializer.toJson<int>(lastReadSeq),
      'mentionedSeq': serializer.toJson<int>(mentionedSeq),
      'manuallyUnread': serializer.toJson<bool?>(manuallyUnread),
      'isPersonalSpace': serializer.toJson<bool>(isPersonalSpace),
      'dmParticipantId': serializer.toJson<String?>(dmParticipantId),
      'dmMemberIds': serializer.toJson<String?>(dmMemberIds),
      'position': serializer.toJson<int>(position),
      'opCursor': serializer.toJson<int?>(opCursor),
      'parentMessageId': serializer.toJson<String?>(parentMessageId),
      'privateUnder': serializer.toJson<String?>(privateUnder),
      'categoryId': serializer.toJson<String?>(categoryId),
      'slowModeSeconds': serializer.toJson<int>(slowModeSeconds),
      'joinMuted': serializer.toJson<bool>(joinMuted),
      'defaultNotification': serializer.toJson<String?>(defaultNotification),
      'createsRooms': serializer.toJson<bool?>(createsRooms),
      'canvasEnabled': serializer.toJson<bool?>(canvasEnabled),
      'voiceEnabled': serializer.toJson<bool?>(voiceEnabled),
      'userLimit': serializer.toJson<int?>(userLimit),
      'roomOwnerId': serializer.toJson<String?>(roomOwnerId),
      'roomLobbyId': serializer.toJson<String?>(roomLobbyId),
      'roomLocked': serializer.toJson<bool?>(roomLocked),
      'restricted': serializer.toJson<bool?>(restricted),
      'discordSync': serializer.toJson<String?>(
          $ChannelsTable.$converterdiscordSyncn.toJson(discordSync)),
    };
  }

  Channel copyWith(
          {String? id,
          String? name,
          String? kind,
          int? createdAt,
          Value<String?> topic = const Value.absent(),
          int? cursor,
          Value<int?> liveSeq = const Value.absent(),
          int? lastReadSeq,
          int? mentionedSeq,
          Value<bool?> manuallyUnread = const Value.absent(),
          bool? isPersonalSpace,
          Value<String?> dmParticipantId = const Value.absent(),
          Value<String?> dmMemberIds = const Value.absent(),
          int? position,
          Value<int?> opCursor = const Value.absent(),
          Value<String?> parentMessageId = const Value.absent(),
          Value<String?> privateUnder = const Value.absent(),
          Value<String?> categoryId = const Value.absent(),
          int? slowModeSeconds,
          bool? joinMuted,
          Value<String?> defaultNotification = const Value.absent(),
          Value<bool?> createsRooms = const Value.absent(),
          Value<bool?> canvasEnabled = const Value.absent(),
          Value<bool?> voiceEnabled = const Value.absent(),
          Value<int?> userLimit = const Value.absent(),
          Value<String?> roomOwnerId = const Value.absent(),
          Value<String?> roomLobbyId = const Value.absent(),
          Value<bool?> roomLocked = const Value.absent(),
          Value<bool?> restricted = const Value.absent(),
          Value<DiscordLinkMode?> discordSync = const Value.absent()}) =>
      Channel(
        id: id ?? this.id,
        name: name ?? this.name,
        kind: kind ?? this.kind,
        createdAt: createdAt ?? this.createdAt,
        topic: topic.present ? topic.value : this.topic,
        cursor: cursor ?? this.cursor,
        liveSeq: liveSeq.present ? liveSeq.value : this.liveSeq,
        lastReadSeq: lastReadSeq ?? this.lastReadSeq,
        mentionedSeq: mentionedSeq ?? this.mentionedSeq,
        manuallyUnread:
            manuallyUnread.present ? manuallyUnread.value : this.manuallyUnread,
        isPersonalSpace: isPersonalSpace ?? this.isPersonalSpace,
        dmParticipantId: dmParticipantId.present
            ? dmParticipantId.value
            : this.dmParticipantId,
        dmMemberIds: dmMemberIds.present ? dmMemberIds.value : this.dmMemberIds,
        position: position ?? this.position,
        opCursor: opCursor.present ? opCursor.value : this.opCursor,
        parentMessageId: parentMessageId.present
            ? parentMessageId.value
            : this.parentMessageId,
        privateUnder:
            privateUnder.present ? privateUnder.value : this.privateUnder,
        categoryId: categoryId.present ? categoryId.value : this.categoryId,
        slowModeSeconds: slowModeSeconds ?? this.slowModeSeconds,
        joinMuted: joinMuted ?? this.joinMuted,
        defaultNotification: defaultNotification.present
            ? defaultNotification.value
            : this.defaultNotification,
        createsRooms:
            createsRooms.present ? createsRooms.value : this.createsRooms,
        canvasEnabled:
            canvasEnabled.present ? canvasEnabled.value : this.canvasEnabled,
        voiceEnabled:
            voiceEnabled.present ? voiceEnabled.value : this.voiceEnabled,
        userLimit: userLimit.present ? userLimit.value : this.userLimit,
        roomOwnerId: roomOwnerId.present ? roomOwnerId.value : this.roomOwnerId,
        roomLobbyId: roomLobbyId.present ? roomLobbyId.value : this.roomLobbyId,
        roomLocked: roomLocked.present ? roomLocked.value : this.roomLocked,
        restricted: restricted.present ? restricted.value : this.restricted,
        discordSync: discordSync.present ? discordSync.value : this.discordSync,
      );
  Channel copyWithCompanion(ChannelsCompanion data) {
    return Channel(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      kind: data.kind.present ? data.kind.value : this.kind,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      topic: data.topic.present ? data.topic.value : this.topic,
      cursor: data.cursor.present ? data.cursor.value : this.cursor,
      liveSeq: data.liveSeq.present ? data.liveSeq.value : this.liveSeq,
      lastReadSeq:
          data.lastReadSeq.present ? data.lastReadSeq.value : this.lastReadSeq,
      mentionedSeq: data.mentionedSeq.present
          ? data.mentionedSeq.value
          : this.mentionedSeq,
      manuallyUnread: data.manuallyUnread.present
          ? data.manuallyUnread.value
          : this.manuallyUnread,
      isPersonalSpace: data.isPersonalSpace.present
          ? data.isPersonalSpace.value
          : this.isPersonalSpace,
      dmParticipantId: data.dmParticipantId.present
          ? data.dmParticipantId.value
          : this.dmParticipantId,
      dmMemberIds:
          data.dmMemberIds.present ? data.dmMemberIds.value : this.dmMemberIds,
      position: data.position.present ? data.position.value : this.position,
      opCursor: data.opCursor.present ? data.opCursor.value : this.opCursor,
      parentMessageId: data.parentMessageId.present
          ? data.parentMessageId.value
          : this.parentMessageId,
      privateUnder: data.privateUnder.present
          ? data.privateUnder.value
          : this.privateUnder,
      categoryId:
          data.categoryId.present ? data.categoryId.value : this.categoryId,
      slowModeSeconds: data.slowModeSeconds.present
          ? data.slowModeSeconds.value
          : this.slowModeSeconds,
      joinMuted: data.joinMuted.present ? data.joinMuted.value : this.joinMuted,
      defaultNotification: data.defaultNotification.present
          ? data.defaultNotification.value
          : this.defaultNotification,
      createsRooms: data.createsRooms.present
          ? data.createsRooms.value
          : this.createsRooms,
      canvasEnabled: data.canvasEnabled.present
          ? data.canvasEnabled.value
          : this.canvasEnabled,
      voiceEnabled: data.voiceEnabled.present
          ? data.voiceEnabled.value
          : this.voiceEnabled,
      userLimit: data.userLimit.present ? data.userLimit.value : this.userLimit,
      roomOwnerId:
          data.roomOwnerId.present ? data.roomOwnerId.value : this.roomOwnerId,
      roomLobbyId:
          data.roomLobbyId.present ? data.roomLobbyId.value : this.roomLobbyId,
      roomLocked:
          data.roomLocked.present ? data.roomLocked.value : this.roomLocked,
      restricted:
          data.restricted.present ? data.restricted.value : this.restricted,
      discordSync:
          data.discordSync.present ? data.discordSync.value : this.discordSync,
    );
  }

  @override
  String toString() {
    return (StringBuffer('Channel(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('kind: $kind, ')
          ..write('createdAt: $createdAt, ')
          ..write('topic: $topic, ')
          ..write('cursor: $cursor, ')
          ..write('liveSeq: $liveSeq, ')
          ..write('lastReadSeq: $lastReadSeq, ')
          ..write('mentionedSeq: $mentionedSeq, ')
          ..write('manuallyUnread: $manuallyUnread, ')
          ..write('isPersonalSpace: $isPersonalSpace, ')
          ..write('dmParticipantId: $dmParticipantId, ')
          ..write('dmMemberIds: $dmMemberIds, ')
          ..write('position: $position, ')
          ..write('opCursor: $opCursor, ')
          ..write('parentMessageId: $parentMessageId, ')
          ..write('privateUnder: $privateUnder, ')
          ..write('categoryId: $categoryId, ')
          ..write('slowModeSeconds: $slowModeSeconds, ')
          ..write('joinMuted: $joinMuted, ')
          ..write('defaultNotification: $defaultNotification, ')
          ..write('createsRooms: $createsRooms, ')
          ..write('canvasEnabled: $canvasEnabled, ')
          ..write('voiceEnabled: $voiceEnabled, ')
          ..write('userLimit: $userLimit, ')
          ..write('roomOwnerId: $roomOwnerId, ')
          ..write('roomLobbyId: $roomLobbyId, ')
          ..write('roomLocked: $roomLocked, ')
          ..write('restricted: $restricted, ')
          ..write('discordSync: $discordSync')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hashAll([
        id,
        name,
        kind,
        createdAt,
        topic,
        cursor,
        liveSeq,
        lastReadSeq,
        mentionedSeq,
        manuallyUnread,
        isPersonalSpace,
        dmParticipantId,
        dmMemberIds,
        position,
        opCursor,
        parentMessageId,
        privateUnder,
        categoryId,
        slowModeSeconds,
        joinMuted,
        defaultNotification,
        createsRooms,
        canvasEnabled,
        voiceEnabled,
        userLimit,
        roomOwnerId,
        roomLobbyId,
        roomLocked,
        restricted,
        discordSync
      ]);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is Channel &&
          other.id == this.id &&
          other.name == this.name &&
          other.kind == this.kind &&
          other.createdAt == this.createdAt &&
          other.topic == this.topic &&
          other.cursor == this.cursor &&
          other.liveSeq == this.liveSeq &&
          other.lastReadSeq == this.lastReadSeq &&
          other.mentionedSeq == this.mentionedSeq &&
          other.manuallyUnread == this.manuallyUnread &&
          other.isPersonalSpace == this.isPersonalSpace &&
          other.dmParticipantId == this.dmParticipantId &&
          other.dmMemberIds == this.dmMemberIds &&
          other.position == this.position &&
          other.opCursor == this.opCursor &&
          other.parentMessageId == this.parentMessageId &&
          other.privateUnder == this.privateUnder &&
          other.categoryId == this.categoryId &&
          other.slowModeSeconds == this.slowModeSeconds &&
          other.joinMuted == this.joinMuted &&
          other.defaultNotification == this.defaultNotification &&
          other.createsRooms == this.createsRooms &&
          other.canvasEnabled == this.canvasEnabled &&
          other.voiceEnabled == this.voiceEnabled &&
          other.userLimit == this.userLimit &&
          other.roomOwnerId == this.roomOwnerId &&
          other.roomLobbyId == this.roomLobbyId &&
          other.roomLocked == this.roomLocked &&
          other.restricted == this.restricted &&
          other.discordSync == this.discordSync);
}

class ChannelsCompanion extends UpdateCompanion<Channel> {
  final Value<String> id;
  final Value<String> name;
  final Value<String> kind;
  final Value<int> createdAt;
  final Value<String?> topic;
  final Value<int> cursor;
  final Value<int?> liveSeq;
  final Value<int> lastReadSeq;
  final Value<int> mentionedSeq;
  final Value<bool?> manuallyUnread;
  final Value<bool> isPersonalSpace;
  final Value<String?> dmParticipantId;
  final Value<String?> dmMemberIds;
  final Value<int> position;
  final Value<int?> opCursor;
  final Value<String?> parentMessageId;
  final Value<String?> privateUnder;
  final Value<String?> categoryId;
  final Value<int> slowModeSeconds;
  final Value<bool> joinMuted;
  final Value<String?> defaultNotification;
  final Value<bool?> createsRooms;
  final Value<bool?> canvasEnabled;
  final Value<bool?> voiceEnabled;
  final Value<int?> userLimit;
  final Value<String?> roomOwnerId;
  final Value<String?> roomLobbyId;
  final Value<bool?> roomLocked;
  final Value<bool?> restricted;
  final Value<DiscordLinkMode?> discordSync;
  final Value<int> rowid;
  const ChannelsCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.kind = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.topic = const Value.absent(),
    this.cursor = const Value.absent(),
    this.liveSeq = const Value.absent(),
    this.lastReadSeq = const Value.absent(),
    this.mentionedSeq = const Value.absent(),
    this.manuallyUnread = const Value.absent(),
    this.isPersonalSpace = const Value.absent(),
    this.dmParticipantId = const Value.absent(),
    this.dmMemberIds = const Value.absent(),
    this.position = const Value.absent(),
    this.opCursor = const Value.absent(),
    this.parentMessageId = const Value.absent(),
    this.privateUnder = const Value.absent(),
    this.categoryId = const Value.absent(),
    this.slowModeSeconds = const Value.absent(),
    this.joinMuted = const Value.absent(),
    this.defaultNotification = const Value.absent(),
    this.createsRooms = const Value.absent(),
    this.canvasEnabled = const Value.absent(),
    this.voiceEnabled = const Value.absent(),
    this.userLimit = const Value.absent(),
    this.roomOwnerId = const Value.absent(),
    this.roomLobbyId = const Value.absent(),
    this.roomLocked = const Value.absent(),
    this.restricted = const Value.absent(),
    this.discordSync = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ChannelsCompanion.insert({
    required String id,
    required String name,
    required String kind,
    required int createdAt,
    this.topic = const Value.absent(),
    this.cursor = const Value.absent(),
    this.liveSeq = const Value.absent(),
    this.lastReadSeq = const Value.absent(),
    this.mentionedSeq = const Value.absent(),
    this.manuallyUnread = const Value.absent(),
    this.isPersonalSpace = const Value.absent(),
    this.dmParticipantId = const Value.absent(),
    this.dmMemberIds = const Value.absent(),
    this.position = const Value.absent(),
    this.opCursor = const Value.absent(),
    this.parentMessageId = const Value.absent(),
    this.privateUnder = const Value.absent(),
    this.categoryId = const Value.absent(),
    this.slowModeSeconds = const Value.absent(),
    this.joinMuted = const Value.absent(),
    this.defaultNotification = const Value.absent(),
    this.createsRooms = const Value.absent(),
    this.canvasEnabled = const Value.absent(),
    this.voiceEnabled = const Value.absent(),
    this.userLimit = const Value.absent(),
    this.roomOwnerId = const Value.absent(),
    this.roomLobbyId = const Value.absent(),
    this.roomLocked = const Value.absent(),
    this.restricted = const Value.absent(),
    this.discordSync = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : id = Value(id),
        name = Value(name),
        kind = Value(kind),
        createdAt = Value(createdAt);
  static Insertable<Channel> custom({
    Expression<String>? id,
    Expression<String>? name,
    Expression<String>? kind,
    Expression<int>? createdAt,
    Expression<String>? topic,
    Expression<int>? cursor,
    Expression<int>? liveSeq,
    Expression<int>? lastReadSeq,
    Expression<int>? mentionedSeq,
    Expression<bool>? manuallyUnread,
    Expression<bool>? isPersonalSpace,
    Expression<String>? dmParticipantId,
    Expression<String>? dmMemberIds,
    Expression<int>? position,
    Expression<int>? opCursor,
    Expression<String>? parentMessageId,
    Expression<String>? privateUnder,
    Expression<String>? categoryId,
    Expression<int>? slowModeSeconds,
    Expression<bool>? joinMuted,
    Expression<String>? defaultNotification,
    Expression<bool>? createsRooms,
    Expression<bool>? canvasEnabled,
    Expression<bool>? voiceEnabled,
    Expression<int>? userLimit,
    Expression<String>? roomOwnerId,
    Expression<String>? roomLobbyId,
    Expression<bool>? roomLocked,
    Expression<bool>? restricted,
    Expression<String>? discordSync,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (kind != null) 'kind': kind,
      if (createdAt != null) 'created_at': createdAt,
      if (topic != null) 'topic': topic,
      if (cursor != null) 'cursor': cursor,
      if (liveSeq != null) 'live_seq': liveSeq,
      if (lastReadSeq != null) 'last_read_seq': lastReadSeq,
      if (mentionedSeq != null) 'mentioned_seq': mentionedSeq,
      if (manuallyUnread != null) 'manually_unread': manuallyUnread,
      if (isPersonalSpace != null) 'is_personal_space': isPersonalSpace,
      if (dmParticipantId != null) 'dm_participant_id': dmParticipantId,
      if (dmMemberIds != null) 'dm_member_ids': dmMemberIds,
      if (position != null) 'position': position,
      if (opCursor != null) 'op_cursor': opCursor,
      if (parentMessageId != null) 'parent_message_id': parentMessageId,
      if (privateUnder != null) 'private_under': privateUnder,
      if (categoryId != null) 'category_id': categoryId,
      if (slowModeSeconds != null) 'slow_mode_seconds': slowModeSeconds,
      if (joinMuted != null) 'join_muted': joinMuted,
      if (defaultNotification != null)
        'default_notification': defaultNotification,
      if (createsRooms != null) 'creates_rooms': createsRooms,
      if (canvasEnabled != null) 'canvas_enabled': canvasEnabled,
      if (voiceEnabled != null) 'voice_enabled': voiceEnabled,
      if (userLimit != null) 'user_limit': userLimit,
      if (roomOwnerId != null) 'room_owner_id': roomOwnerId,
      if (roomLobbyId != null) 'room_lobby_id': roomLobbyId,
      if (roomLocked != null) 'room_locked': roomLocked,
      if (restricted != null) 'restricted': restricted,
      if (discordSync != null) 'discord_sync': discordSync,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ChannelsCompanion copyWith(
      {Value<String>? id,
      Value<String>? name,
      Value<String>? kind,
      Value<int>? createdAt,
      Value<String?>? topic,
      Value<int>? cursor,
      Value<int?>? liveSeq,
      Value<int>? lastReadSeq,
      Value<int>? mentionedSeq,
      Value<bool?>? manuallyUnread,
      Value<bool>? isPersonalSpace,
      Value<String?>? dmParticipantId,
      Value<String?>? dmMemberIds,
      Value<int>? position,
      Value<int?>? opCursor,
      Value<String?>? parentMessageId,
      Value<String?>? privateUnder,
      Value<String?>? categoryId,
      Value<int>? slowModeSeconds,
      Value<bool>? joinMuted,
      Value<String?>? defaultNotification,
      Value<bool?>? createsRooms,
      Value<bool?>? canvasEnabled,
      Value<bool?>? voiceEnabled,
      Value<int?>? userLimit,
      Value<String?>? roomOwnerId,
      Value<String?>? roomLobbyId,
      Value<bool?>? roomLocked,
      Value<bool?>? restricted,
      Value<DiscordLinkMode?>? discordSync,
      Value<int>? rowid}) {
    return ChannelsCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      kind: kind ?? this.kind,
      createdAt: createdAt ?? this.createdAt,
      topic: topic ?? this.topic,
      cursor: cursor ?? this.cursor,
      liveSeq: liveSeq ?? this.liveSeq,
      lastReadSeq: lastReadSeq ?? this.lastReadSeq,
      mentionedSeq: mentionedSeq ?? this.mentionedSeq,
      manuallyUnread: manuallyUnread ?? this.manuallyUnread,
      isPersonalSpace: isPersonalSpace ?? this.isPersonalSpace,
      dmParticipantId: dmParticipantId ?? this.dmParticipantId,
      dmMemberIds: dmMemberIds ?? this.dmMemberIds,
      position: position ?? this.position,
      opCursor: opCursor ?? this.opCursor,
      parentMessageId: parentMessageId ?? this.parentMessageId,
      privateUnder: privateUnder ?? this.privateUnder,
      categoryId: categoryId ?? this.categoryId,
      slowModeSeconds: slowModeSeconds ?? this.slowModeSeconds,
      joinMuted: joinMuted ?? this.joinMuted,
      defaultNotification: defaultNotification ?? this.defaultNotification,
      createsRooms: createsRooms ?? this.createsRooms,
      canvasEnabled: canvasEnabled ?? this.canvasEnabled,
      voiceEnabled: voiceEnabled ?? this.voiceEnabled,
      userLimit: userLimit ?? this.userLimit,
      roomOwnerId: roomOwnerId ?? this.roomOwnerId,
      roomLobbyId: roomLobbyId ?? this.roomLobbyId,
      roomLocked: roomLocked ?? this.roomLocked,
      restricted: restricted ?? this.restricted,
      discordSync: discordSync ?? this.discordSync,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<int>(createdAt.value);
    }
    if (topic.present) {
      map['topic'] = Variable<String>(topic.value);
    }
    if (cursor.present) {
      map['cursor'] = Variable<int>(cursor.value);
    }
    if (liveSeq.present) {
      map['live_seq'] = Variable<int>(liveSeq.value);
    }
    if (lastReadSeq.present) {
      map['last_read_seq'] = Variable<int>(lastReadSeq.value);
    }
    if (mentionedSeq.present) {
      map['mentioned_seq'] = Variable<int>(mentionedSeq.value);
    }
    if (manuallyUnread.present) {
      map['manually_unread'] = Variable<bool>(manuallyUnread.value);
    }
    if (isPersonalSpace.present) {
      map['is_personal_space'] = Variable<bool>(isPersonalSpace.value);
    }
    if (dmParticipantId.present) {
      map['dm_participant_id'] = Variable<String>(dmParticipantId.value);
    }
    if (dmMemberIds.present) {
      map['dm_member_ids'] = Variable<String>(dmMemberIds.value);
    }
    if (position.present) {
      map['position'] = Variable<int>(position.value);
    }
    if (opCursor.present) {
      map['op_cursor'] = Variable<int>(opCursor.value);
    }
    if (parentMessageId.present) {
      map['parent_message_id'] = Variable<String>(parentMessageId.value);
    }
    if (privateUnder.present) {
      map['private_under'] = Variable<String>(privateUnder.value);
    }
    if (categoryId.present) {
      map['category_id'] = Variable<String>(categoryId.value);
    }
    if (slowModeSeconds.present) {
      map['slow_mode_seconds'] = Variable<int>(slowModeSeconds.value);
    }
    if (joinMuted.present) {
      map['join_muted'] = Variable<bool>(joinMuted.value);
    }
    if (defaultNotification.present) {
      map['default_notification'] = Variable<String>(defaultNotification.value);
    }
    if (createsRooms.present) {
      map['creates_rooms'] = Variable<bool>(createsRooms.value);
    }
    if (canvasEnabled.present) {
      map['canvas_enabled'] = Variable<bool>(canvasEnabled.value);
    }
    if (voiceEnabled.present) {
      map['voice_enabled'] = Variable<bool>(voiceEnabled.value);
    }
    if (userLimit.present) {
      map['user_limit'] = Variable<int>(userLimit.value);
    }
    if (roomOwnerId.present) {
      map['room_owner_id'] = Variable<String>(roomOwnerId.value);
    }
    if (roomLobbyId.present) {
      map['room_lobby_id'] = Variable<String>(roomLobbyId.value);
    }
    if (roomLocked.present) {
      map['room_locked'] = Variable<bool>(roomLocked.value);
    }
    if (restricted.present) {
      map['restricted'] = Variable<bool>(restricted.value);
    }
    if (discordSync.present) {
      map['discord_sync'] = Variable<String>(
          $ChannelsTable.$converterdiscordSyncn.toSql(discordSync.value));
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ChannelsCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('kind: $kind, ')
          ..write('createdAt: $createdAt, ')
          ..write('topic: $topic, ')
          ..write('cursor: $cursor, ')
          ..write('liveSeq: $liveSeq, ')
          ..write('lastReadSeq: $lastReadSeq, ')
          ..write('mentionedSeq: $mentionedSeq, ')
          ..write('manuallyUnread: $manuallyUnread, ')
          ..write('isPersonalSpace: $isPersonalSpace, ')
          ..write('dmParticipantId: $dmParticipantId, ')
          ..write('dmMemberIds: $dmMemberIds, ')
          ..write('position: $position, ')
          ..write('opCursor: $opCursor, ')
          ..write('parentMessageId: $parentMessageId, ')
          ..write('privateUnder: $privateUnder, ')
          ..write('categoryId: $categoryId, ')
          ..write('slowModeSeconds: $slowModeSeconds, ')
          ..write('joinMuted: $joinMuted, ')
          ..write('defaultNotification: $defaultNotification, ')
          ..write('createsRooms: $createsRooms, ')
          ..write('canvasEnabled: $canvasEnabled, ')
          ..write('voiceEnabled: $voiceEnabled, ')
          ..write('userLimit: $userLimit, ')
          ..write('roomOwnerId: $roomOwnerId, ')
          ..write('roomLobbyId: $roomLobbyId, ')
          ..write('roomLocked: $roomLocked, ')
          ..write('restricted: $restricted, ')
          ..write('discordSync: $discordSync, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $MessagesTable extends Messages
    with TableInfo<$MessagesTable, MessageRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $MessagesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
      'id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _channelIdMeta =
      const VerificationMeta('channelId');
  @override
  late final GeneratedColumn<String> channelId = GeneratedColumn<String>(
      'channel_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _authorIdMeta =
      const VerificationMeta('authorId');
  @override
  late final GeneratedColumn<String> authorId = GeneratedColumn<String>(
      'author_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _authorDisplayNameMeta =
      const VerificationMeta('authorDisplayName');
  @override
  late final GeneratedColumn<String> authorDisplayName =
      GeneratedColumn<String>('author_display_name', aliasedName, true,
          type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _seqMeta = const VerificationMeta('seq');
  @override
  late final GeneratedColumn<int> seq = GeneratedColumn<int>(
      'seq', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _contentMeta =
      const VerificationMeta('content');
  @override
  late final GeneratedColumn<String> content = GeneratedColumn<String>(
      'content', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _createdAtMeta =
      const VerificationMeta('createdAt');
  @override
  late final GeneratedColumn<int> createdAt = GeneratedColumn<int>(
      'created_at', aliasedName, false,
      type: DriftSqlType.int, requiredDuringInsert: true);
  static const VerificationMeta _editedAtMeta =
      const VerificationMeta('editedAt');
  @override
  late final GeneratedColumn<int> editedAt = GeneratedColumn<int>(
      'edited_at', aliasedName, true,
      type: DriftSqlType.int, requiredDuringInsert: false);
  static const VerificationMeta _replyToIdMeta =
      const VerificationMeta('replyToId');
  @override
  late final GeneratedColumn<String> replyToId = GeneratedColumn<String>(
      'reply_to_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _forwardedMessageIdMeta =
      const VerificationMeta('forwardedMessageId');
  @override
  late final GeneratedColumn<String> forwardedMessageId =
      GeneratedColumn<String>('forwarded_message_id', aliasedName, true,
          type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _forwardedChannelIdMeta =
      const VerificationMeta('forwardedChannelId');
  @override
  late final GeneratedColumn<String> forwardedChannelId =
      GeneratedColumn<String>('forwarded_channel_id', aliasedName, true,
          type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _forwardedAuthorIdMeta =
      const VerificationMeta('forwardedAuthorId');
  @override
  late final GeneratedColumn<String> forwardedAuthorId =
      GeneratedColumn<String>('forwarded_author_id', aliasedName, true,
          type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _forwardedAuthorDisplayNameMeta =
      const VerificationMeta('forwardedAuthorDisplayName');
  @override
  late final GeneratedColumn<String> forwardedAuthorDisplayName =
      GeneratedColumn<String>(
          'forwarded_author_display_name', aliasedName, true,
          type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _forwardedAuthorAvatarUpdatedAtMeta =
      const VerificationMeta('forwardedAuthorAvatarUpdatedAt');
  @override
  late final GeneratedColumn<int> forwardedAuthorAvatarUpdatedAt =
      GeneratedColumn<int>(
          'forwarded_author_avatar_updated_at', aliasedName, true,
          type: DriftSqlType.int, requiredDuringInsert: false);
  static const VerificationMeta _forwardedCreatedAtMeta =
      const VerificationMeta('forwardedCreatedAt');
  @override
  late final GeneratedColumn<int> forwardedCreatedAt = GeneratedColumn<int>(
      'forwarded_created_at', aliasedName, true,
      type: DriftSqlType.int, requiredDuringInsert: false);
  static const VerificationMeta _forwardedContentMeta =
      const VerificationMeta('forwardedContent');
  @override
  late final GeneratedColumn<String> forwardedContent = GeneratedColumn<String>(
      'forwarded_content', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _forwardedRemovedMeta =
      const VerificationMeta('forwardedRemoved');
  @override
  late final GeneratedColumn<bool> forwardedRemoved = GeneratedColumn<bool>(
      'forwarded_removed', aliasedName, false,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("forwarded_removed" IN (0, 1))'),
      defaultValue: const Constant(false));
  static const VerificationMeta _linkPreviewsRemovedMeta =
      const VerificationMeta('linkPreviewsRemoved');
  @override
  late final GeneratedColumn<bool> linkPreviewsRemoved = GeneratedColumn<bool>(
      'link_previews_removed', aliasedName, false,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("link_previews_removed" IN (0, 1))'),
      defaultValue: const Constant(false));
  static const VerificationMeta _mentionsMeMeta =
      const VerificationMeta('mentionsMe');
  @override
  late final GeneratedColumn<bool> mentionsMe = GeneratedColumn<bool>(
      'mentions_me', aliasedName, false,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('CHECK ("mentions_me" IN (0, 1))'),
      defaultValue: const Constant(false));
  static const VerificationMeta _mentionUnsureMeta =
      const VerificationMeta('mentionUnsure');
  @override
  late final GeneratedColumn<bool> mentionUnsure = GeneratedColumn<bool>(
      'mention_unsure', aliasedName, false,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("mention_unsure" IN (0, 1))'),
      defaultValue: const Constant(false));
  static const VerificationMeta _pendingMeta =
      const VerificationMeta('pending');
  @override
  late final GeneratedColumn<bool> pending = GeneratedColumn<bool>(
      'pending', aliasedName, false,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('CHECK ("pending" IN (0, 1))'),
      defaultValue: const Constant(false));
  static const VerificationMeta _failedMeta = const VerificationMeta('failed');
  @override
  late final GeneratedColumn<bool> failed = GeneratedColumn<bool>(
      'failed', aliasedName, false,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('CHECK ("failed" IN (0, 1))'),
      defaultValue: const Constant(false));
  static const VerificationMeta _failureReasonMeta =
      const VerificationMeta('failureReason');
  @override
  late final GeneratedColumn<String> failureReason = GeneratedColumn<String>(
      'failure_reason', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _gistMeta = const VerificationMeta('gist');
  @override
  late final GeneratedColumn<String> gist = GeneratedColumn<String>(
      'gist', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _copiedMentionsMeta =
      const VerificationMeta('copiedMentions');
  @override
  late final GeneratedColumn<String> copiedMentions = GeneratedColumn<String>(
      'copied_mentions', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _forwardedMentionsMeta =
      const VerificationMeta('forwardedMentions');
  @override
  late final GeneratedColumn<String> forwardedMentions =
      GeneratedColumn<String>('forwarded_mentions', aliasedName, true,
          type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _onDiscordMeta =
      const VerificationMeta('onDiscord');
  @override
  late final GeneratedColumn<bool> onDiscord = GeneratedColumn<bool>(
      'on_discord', aliasedName, false,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('CHECK ("on_discord" IN (0, 1))'),
      defaultValue: const Constant(false));
  @override
  late final GeneratedColumnWithTypeConverter<DiscordReply?, String>
      sentToDiscord = GeneratedColumn<String>(
              'sent_to_discord', aliasedName, true,
              type: DriftSqlType.string, requiredDuringInsert: false)
          .withConverter<DiscordReply?>(
              $MessagesTable.$convertersentToDiscordn);
  @override
  List<GeneratedColumn> get $columns => [
        id,
        channelId,
        authorId,
        authorDisplayName,
        seq,
        content,
        createdAt,
        editedAt,
        replyToId,
        forwardedMessageId,
        forwardedChannelId,
        forwardedAuthorId,
        forwardedAuthorDisplayName,
        forwardedAuthorAvatarUpdatedAt,
        forwardedCreatedAt,
        forwardedContent,
        forwardedRemoved,
        linkPreviewsRemoved,
        mentionsMe,
        mentionUnsure,
        pending,
        failed,
        failureReason,
        gist,
        copiedMentions,
        forwardedMentions,
        onDiscord,
        sentToDiscord
      ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'messages';
  @override
  VerificationContext validateIntegrity(Insertable<MessageRow> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('channel_id')) {
      context.handle(_channelIdMeta,
          channelId.isAcceptableOrUnknown(data['channel_id']!, _channelIdMeta));
    } else if (isInserting) {
      context.missing(_channelIdMeta);
    }
    if (data.containsKey('author_id')) {
      context.handle(_authorIdMeta,
          authorId.isAcceptableOrUnknown(data['author_id']!, _authorIdMeta));
    }
    if (data.containsKey('author_display_name')) {
      context.handle(
          _authorDisplayNameMeta,
          authorDisplayName.isAcceptableOrUnknown(
              data['author_display_name']!, _authorDisplayNameMeta));
    }
    if (data.containsKey('seq')) {
      context.handle(
          _seqMeta, seq.isAcceptableOrUnknown(data['seq']!, _seqMeta));
    }
    if (data.containsKey('content')) {
      context.handle(_contentMeta,
          content.isAcceptableOrUnknown(data['content']!, _contentMeta));
    } else if (isInserting) {
      context.missing(_contentMeta);
    }
    if (data.containsKey('created_at')) {
      context.handle(_createdAtMeta,
          createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta));
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('edited_at')) {
      context.handle(_editedAtMeta,
          editedAt.isAcceptableOrUnknown(data['edited_at']!, _editedAtMeta));
    }
    if (data.containsKey('reply_to_id')) {
      context.handle(
          _replyToIdMeta,
          replyToId.isAcceptableOrUnknown(
              data['reply_to_id']!, _replyToIdMeta));
    }
    if (data.containsKey('forwarded_message_id')) {
      context.handle(
          _forwardedMessageIdMeta,
          forwardedMessageId.isAcceptableOrUnknown(
              data['forwarded_message_id']!, _forwardedMessageIdMeta));
    }
    if (data.containsKey('forwarded_channel_id')) {
      context.handle(
          _forwardedChannelIdMeta,
          forwardedChannelId.isAcceptableOrUnknown(
              data['forwarded_channel_id']!, _forwardedChannelIdMeta));
    }
    if (data.containsKey('forwarded_author_id')) {
      context.handle(
          _forwardedAuthorIdMeta,
          forwardedAuthorId.isAcceptableOrUnknown(
              data['forwarded_author_id']!, _forwardedAuthorIdMeta));
    }
    if (data.containsKey('forwarded_author_display_name')) {
      context.handle(
          _forwardedAuthorDisplayNameMeta,
          forwardedAuthorDisplayName.isAcceptableOrUnknown(
              data['forwarded_author_display_name']!,
              _forwardedAuthorDisplayNameMeta));
    }
    if (data.containsKey('forwarded_author_avatar_updated_at')) {
      context.handle(
          _forwardedAuthorAvatarUpdatedAtMeta,
          forwardedAuthorAvatarUpdatedAt.isAcceptableOrUnknown(
              data['forwarded_author_avatar_updated_at']!,
              _forwardedAuthorAvatarUpdatedAtMeta));
    }
    if (data.containsKey('forwarded_created_at')) {
      context.handle(
          _forwardedCreatedAtMeta,
          forwardedCreatedAt.isAcceptableOrUnknown(
              data['forwarded_created_at']!, _forwardedCreatedAtMeta));
    }
    if (data.containsKey('forwarded_content')) {
      context.handle(
          _forwardedContentMeta,
          forwardedContent.isAcceptableOrUnknown(
              data['forwarded_content']!, _forwardedContentMeta));
    }
    if (data.containsKey('forwarded_removed')) {
      context.handle(
          _forwardedRemovedMeta,
          forwardedRemoved.isAcceptableOrUnknown(
              data['forwarded_removed']!, _forwardedRemovedMeta));
    }
    if (data.containsKey('link_previews_removed')) {
      context.handle(
          _linkPreviewsRemovedMeta,
          linkPreviewsRemoved.isAcceptableOrUnknown(
              data['link_previews_removed']!, _linkPreviewsRemovedMeta));
    }
    if (data.containsKey('mentions_me')) {
      context.handle(
          _mentionsMeMeta,
          mentionsMe.isAcceptableOrUnknown(
              data['mentions_me']!, _mentionsMeMeta));
    }
    if (data.containsKey('mention_unsure')) {
      context.handle(
          _mentionUnsureMeta,
          mentionUnsure.isAcceptableOrUnknown(
              data['mention_unsure']!, _mentionUnsureMeta));
    }
    if (data.containsKey('pending')) {
      context.handle(_pendingMeta,
          pending.isAcceptableOrUnknown(data['pending']!, _pendingMeta));
    }
    if (data.containsKey('failed')) {
      context.handle(_failedMeta,
          failed.isAcceptableOrUnknown(data['failed']!, _failedMeta));
    }
    if (data.containsKey('failure_reason')) {
      context.handle(
          _failureReasonMeta,
          failureReason.isAcceptableOrUnknown(
              data['failure_reason']!, _failureReasonMeta));
    }
    if (data.containsKey('gist')) {
      context.handle(
          _gistMeta, gist.isAcceptableOrUnknown(data['gist']!, _gistMeta));
    }
    if (data.containsKey('copied_mentions')) {
      context.handle(
          _copiedMentionsMeta,
          copiedMentions.isAcceptableOrUnknown(
              data['copied_mentions']!, _copiedMentionsMeta));
    }
    if (data.containsKey('forwarded_mentions')) {
      context.handle(
          _forwardedMentionsMeta,
          forwardedMentions.isAcceptableOrUnknown(
              data['forwarded_mentions']!, _forwardedMentionsMeta));
    }
    if (data.containsKey('on_discord')) {
      context.handle(_onDiscordMeta,
          onDiscord.isAcceptableOrUnknown(data['on_discord']!, _onDiscordMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  MessageRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return MessageRow(
      id: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}id'])!,
      channelId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}channel_id'])!,
      authorId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}author_id']),
      authorDisplayName: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}author_display_name']),
      seq: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}seq'])!,
      content: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}content'])!,
      createdAt: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}created_at'])!,
      editedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}edited_at']),
      replyToId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}reply_to_id']),
      forwardedMessageId: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}forwarded_message_id']),
      forwardedChannelId: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}forwarded_channel_id']),
      forwardedAuthorId: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}forwarded_author_id']),
      forwardedAuthorDisplayName: attachedDatabase.typeMapping.read(
          DriftSqlType.string,
          data['${effectivePrefix}forwarded_author_display_name']),
      forwardedAuthorAvatarUpdatedAt: attachedDatabase.typeMapping.read(
          DriftSqlType.int,
          data['${effectivePrefix}forwarded_author_avatar_updated_at']),
      forwardedCreatedAt: attachedDatabase.typeMapping.read(
          DriftSqlType.int, data['${effectivePrefix}forwarded_created_at']),
      forwardedContent: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}forwarded_content']),
      forwardedRemoved: attachedDatabase.typeMapping.read(
          DriftSqlType.bool, data['${effectivePrefix}forwarded_removed'])!,
      linkPreviewsRemoved: attachedDatabase.typeMapping.read(
          DriftSqlType.bool, data['${effectivePrefix}link_previews_removed'])!,
      mentionsMe: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}mentions_me'])!,
      mentionUnsure: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}mention_unsure'])!,
      pending: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}pending'])!,
      failed: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}failed'])!,
      failureReason: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}failure_reason']),
      gist: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}gist']),
      copiedMentions: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}copied_mentions']),
      forwardedMentions: attachedDatabase.typeMapping.read(
          DriftSqlType.string, data['${effectivePrefix}forwarded_mentions']),
      onDiscord: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}on_discord'])!,
      sentToDiscord: $MessagesTable.$convertersentToDiscordn.fromSql(
          attachedDatabase.typeMapping.read(
              DriftSqlType.string, data['${effectivePrefix}sent_to_discord'])),
    );
  }

  @override
  $MessagesTable createAlias(String alias) {
    return $MessagesTable(attachedDatabase, alias);
  }

  static JsonTypeConverter2<DiscordReply, String, String>
      $convertersentToDiscord =
      const EnumNameConverter<DiscordReply>(DiscordReply.values);
  static JsonTypeConverter2<DiscordReply?, String?, String?>
      $convertersentToDiscordn =
      JsonTypeConverter2.asNullable($convertersentToDiscord);
}

class MessageRow extends DataClass implements Insertable<MessageRow> {
  final String id;
  final String channelId;
  final String? authorId;

  /// Sent with the message so rendering a channel needs no lookup per sender.
  /// Null when the author was anonymized, exactly as [authorId] is.
  final String? authorDisplayName;

  /// Server order key. Zero while a message is only local (an optimistic echo
  /// that has not been acknowledged yet), so pending messages sort last.
  final int seq;
  final String content;
  final int createdAt;
  final int? editedAt;

  /// The message this one replies to, or null. Only ever the id: the
  /// parent's own content, author and liveness are read by looking that id
  /// up in this same table, never copied onto this row - there is nothing
  /// here for an edit or delete of the parent to leave stale.
  final String? replyToId;

  /// What this message forwards, snapshotted by the server when the forward
  /// was sent - all null together on a message that forwards nothing.
  ///
  /// Copied onto this row rather than resolved like [replyToId], because a
  /// forward's origin is in another channel this cache may not hold at all,
  /// and outlives being edited or deleted there. Nothing here goes stale:
  /// the snapshot is what was passed on, not what the original says now.
  final String? forwardedMessageId;
  final String? forwardedChannelId;
  final String? forwardedAuthorId;
  final String? forwardedAuthorDisplayName;
  final int? forwardedAuthorAvatarUpdatedAt;
  final int? forwardedCreatedAt;
  final String? forwardedContent;

  /// The forward's original was deleted or aged out; the snapshot is blank.
  final bool forwardedRemoved;

  /// The author or a moderator removed this message's link-preview cards.
  /// Stored so a cold start hides them without a REST read; nothing clears it.
  final bool linkPreviewsRemoved;

  /// Whether this message mentions the reader, as the server last said.
  /// Lets a deleted mention walk the channel's `mentionedSeq` back to the one before it.
  final bool mentionsMe;

  /// A catch-up edit op hit a held mention and carried no flag, so only the server's mention marker can say whether it survived.
  final bool mentionUnsure;

  /// True while the send is in flight. The UI shows these differently and they
  /// are replaced in place by the server's copy on acknowledgement.
  final bool pending;

  /// True when the send failed and the user can retry it.
  final bool failed;

  /// Why [failed] is true, in the server's own words (its `error` body, or a
  /// transport failure's own message) - never a generic "send failed" with
  /// nothing behind it. Null whenever [failed] is false.
  final String? failureReason;

  /// What the message carries beside its text, as [MessageGist] writes it, so a
  /// list can name a photo without a request. Null when it carries nothing, and
  /// on a row stored before this was kept.
  final String? gist;

  /// Whom [content] and [forwardedContent] mean, as `encodeMentions` writes it
  /// and always written with the text it belongs to.
  final String? copiedMentions;
  final String? forwardedMentions;

  /// It came from Discord, and a reply can go there.
  final bool onDiscord;

  /// How this reply stands on Discord. On an unsent row it is the writer's
  /// choice, which a retry carries again.
  final DiscordReply? sentToDiscord;
  const MessageRow(
      {required this.id,
      required this.channelId,
      this.authorId,
      this.authorDisplayName,
      required this.seq,
      required this.content,
      required this.createdAt,
      this.editedAt,
      this.replyToId,
      this.forwardedMessageId,
      this.forwardedChannelId,
      this.forwardedAuthorId,
      this.forwardedAuthorDisplayName,
      this.forwardedAuthorAvatarUpdatedAt,
      this.forwardedCreatedAt,
      this.forwardedContent,
      required this.forwardedRemoved,
      required this.linkPreviewsRemoved,
      required this.mentionsMe,
      required this.mentionUnsure,
      required this.pending,
      required this.failed,
      this.failureReason,
      this.gist,
      this.copiedMentions,
      this.forwardedMentions,
      required this.onDiscord,
      this.sentToDiscord});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['channel_id'] = Variable<String>(channelId);
    if (!nullToAbsent || authorId != null) {
      map['author_id'] = Variable<String>(authorId);
    }
    if (!nullToAbsent || authorDisplayName != null) {
      map['author_display_name'] = Variable<String>(authorDisplayName);
    }
    map['seq'] = Variable<int>(seq);
    map['content'] = Variable<String>(content);
    map['created_at'] = Variable<int>(createdAt);
    if (!nullToAbsent || editedAt != null) {
      map['edited_at'] = Variable<int>(editedAt);
    }
    if (!nullToAbsent || replyToId != null) {
      map['reply_to_id'] = Variable<String>(replyToId);
    }
    if (!nullToAbsent || forwardedMessageId != null) {
      map['forwarded_message_id'] = Variable<String>(forwardedMessageId);
    }
    if (!nullToAbsent || forwardedChannelId != null) {
      map['forwarded_channel_id'] = Variable<String>(forwardedChannelId);
    }
    if (!nullToAbsent || forwardedAuthorId != null) {
      map['forwarded_author_id'] = Variable<String>(forwardedAuthorId);
    }
    if (!nullToAbsent || forwardedAuthorDisplayName != null) {
      map['forwarded_author_display_name'] =
          Variable<String>(forwardedAuthorDisplayName);
    }
    if (!nullToAbsent || forwardedAuthorAvatarUpdatedAt != null) {
      map['forwarded_author_avatar_updated_at'] =
          Variable<int>(forwardedAuthorAvatarUpdatedAt);
    }
    if (!nullToAbsent || forwardedCreatedAt != null) {
      map['forwarded_created_at'] = Variable<int>(forwardedCreatedAt);
    }
    if (!nullToAbsent || forwardedContent != null) {
      map['forwarded_content'] = Variable<String>(forwardedContent);
    }
    map['forwarded_removed'] = Variable<bool>(forwardedRemoved);
    map['link_previews_removed'] = Variable<bool>(linkPreviewsRemoved);
    map['mentions_me'] = Variable<bool>(mentionsMe);
    map['mention_unsure'] = Variable<bool>(mentionUnsure);
    map['pending'] = Variable<bool>(pending);
    map['failed'] = Variable<bool>(failed);
    if (!nullToAbsent || failureReason != null) {
      map['failure_reason'] = Variable<String>(failureReason);
    }
    if (!nullToAbsent || gist != null) {
      map['gist'] = Variable<String>(gist);
    }
    if (!nullToAbsent || copiedMentions != null) {
      map['copied_mentions'] = Variable<String>(copiedMentions);
    }
    if (!nullToAbsent || forwardedMentions != null) {
      map['forwarded_mentions'] = Variable<String>(forwardedMentions);
    }
    map['on_discord'] = Variable<bool>(onDiscord);
    if (!nullToAbsent || sentToDiscord != null) {
      map['sent_to_discord'] = Variable<String>(
          $MessagesTable.$convertersentToDiscordn.toSql(sentToDiscord));
    }
    return map;
  }

  MessagesCompanion toCompanion(bool nullToAbsent) {
    return MessagesCompanion(
      id: Value(id),
      channelId: Value(channelId),
      authorId: authorId == null && nullToAbsent
          ? const Value.absent()
          : Value(authorId),
      authorDisplayName: authorDisplayName == null && nullToAbsent
          ? const Value.absent()
          : Value(authorDisplayName),
      seq: Value(seq),
      content: Value(content),
      createdAt: Value(createdAt),
      editedAt: editedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(editedAt),
      replyToId: replyToId == null && nullToAbsent
          ? const Value.absent()
          : Value(replyToId),
      forwardedMessageId: forwardedMessageId == null && nullToAbsent
          ? const Value.absent()
          : Value(forwardedMessageId),
      forwardedChannelId: forwardedChannelId == null && nullToAbsent
          ? const Value.absent()
          : Value(forwardedChannelId),
      forwardedAuthorId: forwardedAuthorId == null && nullToAbsent
          ? const Value.absent()
          : Value(forwardedAuthorId),
      forwardedAuthorDisplayName:
          forwardedAuthorDisplayName == null && nullToAbsent
              ? const Value.absent()
              : Value(forwardedAuthorDisplayName),
      forwardedAuthorAvatarUpdatedAt:
          forwardedAuthorAvatarUpdatedAt == null && nullToAbsent
              ? const Value.absent()
              : Value(forwardedAuthorAvatarUpdatedAt),
      forwardedCreatedAt: forwardedCreatedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(forwardedCreatedAt),
      forwardedContent: forwardedContent == null && nullToAbsent
          ? const Value.absent()
          : Value(forwardedContent),
      forwardedRemoved: Value(forwardedRemoved),
      linkPreviewsRemoved: Value(linkPreviewsRemoved),
      mentionsMe: Value(mentionsMe),
      mentionUnsure: Value(mentionUnsure),
      pending: Value(pending),
      failed: Value(failed),
      failureReason: failureReason == null && nullToAbsent
          ? const Value.absent()
          : Value(failureReason),
      gist: gist == null && nullToAbsent ? const Value.absent() : Value(gist),
      copiedMentions: copiedMentions == null && nullToAbsent
          ? const Value.absent()
          : Value(copiedMentions),
      forwardedMentions: forwardedMentions == null && nullToAbsent
          ? const Value.absent()
          : Value(forwardedMentions),
      onDiscord: Value(onDiscord),
      sentToDiscord: sentToDiscord == null && nullToAbsent
          ? const Value.absent()
          : Value(sentToDiscord),
    );
  }

  factory MessageRow.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return MessageRow(
      id: serializer.fromJson<String>(json['id']),
      channelId: serializer.fromJson<String>(json['channelId']),
      authorId: serializer.fromJson<String?>(json['authorId']),
      authorDisplayName:
          serializer.fromJson<String?>(json['authorDisplayName']),
      seq: serializer.fromJson<int>(json['seq']),
      content: serializer.fromJson<String>(json['content']),
      createdAt: serializer.fromJson<int>(json['createdAt']),
      editedAt: serializer.fromJson<int?>(json['editedAt']),
      replyToId: serializer.fromJson<String?>(json['replyToId']),
      forwardedMessageId:
          serializer.fromJson<String?>(json['forwardedMessageId']),
      forwardedChannelId:
          serializer.fromJson<String?>(json['forwardedChannelId']),
      forwardedAuthorId:
          serializer.fromJson<String?>(json['forwardedAuthorId']),
      forwardedAuthorDisplayName:
          serializer.fromJson<String?>(json['forwardedAuthorDisplayName']),
      forwardedAuthorAvatarUpdatedAt:
          serializer.fromJson<int?>(json['forwardedAuthorAvatarUpdatedAt']),
      forwardedCreatedAt: serializer.fromJson<int?>(json['forwardedCreatedAt']),
      forwardedContent: serializer.fromJson<String?>(json['forwardedContent']),
      forwardedRemoved: serializer.fromJson<bool>(json['forwardedRemoved']),
      linkPreviewsRemoved:
          serializer.fromJson<bool>(json['linkPreviewsRemoved']),
      mentionsMe: serializer.fromJson<bool>(json['mentionsMe']),
      mentionUnsure: serializer.fromJson<bool>(json['mentionUnsure']),
      pending: serializer.fromJson<bool>(json['pending']),
      failed: serializer.fromJson<bool>(json['failed']),
      failureReason: serializer.fromJson<String?>(json['failureReason']),
      gist: serializer.fromJson<String?>(json['gist']),
      copiedMentions: serializer.fromJson<String?>(json['copiedMentions']),
      forwardedMentions:
          serializer.fromJson<String?>(json['forwardedMentions']),
      onDiscord: serializer.fromJson<bool>(json['onDiscord']),
      sentToDiscord: $MessagesTable.$convertersentToDiscordn
          .fromJson(serializer.fromJson<String?>(json['sentToDiscord'])),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'channelId': serializer.toJson<String>(channelId),
      'authorId': serializer.toJson<String?>(authorId),
      'authorDisplayName': serializer.toJson<String?>(authorDisplayName),
      'seq': serializer.toJson<int>(seq),
      'content': serializer.toJson<String>(content),
      'createdAt': serializer.toJson<int>(createdAt),
      'editedAt': serializer.toJson<int?>(editedAt),
      'replyToId': serializer.toJson<String?>(replyToId),
      'forwardedMessageId': serializer.toJson<String?>(forwardedMessageId),
      'forwardedChannelId': serializer.toJson<String?>(forwardedChannelId),
      'forwardedAuthorId': serializer.toJson<String?>(forwardedAuthorId),
      'forwardedAuthorDisplayName':
          serializer.toJson<String?>(forwardedAuthorDisplayName),
      'forwardedAuthorAvatarUpdatedAt':
          serializer.toJson<int?>(forwardedAuthorAvatarUpdatedAt),
      'forwardedCreatedAt': serializer.toJson<int?>(forwardedCreatedAt),
      'forwardedContent': serializer.toJson<String?>(forwardedContent),
      'forwardedRemoved': serializer.toJson<bool>(forwardedRemoved),
      'linkPreviewsRemoved': serializer.toJson<bool>(linkPreviewsRemoved),
      'mentionsMe': serializer.toJson<bool>(mentionsMe),
      'mentionUnsure': serializer.toJson<bool>(mentionUnsure),
      'pending': serializer.toJson<bool>(pending),
      'failed': serializer.toJson<bool>(failed),
      'failureReason': serializer.toJson<String?>(failureReason),
      'gist': serializer.toJson<String?>(gist),
      'copiedMentions': serializer.toJson<String?>(copiedMentions),
      'forwardedMentions': serializer.toJson<String?>(forwardedMentions),
      'onDiscord': serializer.toJson<bool>(onDiscord),
      'sentToDiscord': serializer.toJson<String?>(
          $MessagesTable.$convertersentToDiscordn.toJson(sentToDiscord)),
    };
  }

  MessageRow copyWith(
          {String? id,
          String? channelId,
          Value<String?> authorId = const Value.absent(),
          Value<String?> authorDisplayName = const Value.absent(),
          int? seq,
          String? content,
          int? createdAt,
          Value<int?> editedAt = const Value.absent(),
          Value<String?> replyToId = const Value.absent(),
          Value<String?> forwardedMessageId = const Value.absent(),
          Value<String?> forwardedChannelId = const Value.absent(),
          Value<String?> forwardedAuthorId = const Value.absent(),
          Value<String?> forwardedAuthorDisplayName = const Value.absent(),
          Value<int?> forwardedAuthorAvatarUpdatedAt = const Value.absent(),
          Value<int?> forwardedCreatedAt = const Value.absent(),
          Value<String?> forwardedContent = const Value.absent(),
          bool? forwardedRemoved,
          bool? linkPreviewsRemoved,
          bool? mentionsMe,
          bool? mentionUnsure,
          bool? pending,
          bool? failed,
          Value<String?> failureReason = const Value.absent(),
          Value<String?> gist = const Value.absent(),
          Value<String?> copiedMentions = const Value.absent(),
          Value<String?> forwardedMentions = const Value.absent(),
          bool? onDiscord,
          Value<DiscordReply?> sentToDiscord = const Value.absent()}) =>
      MessageRow(
        id: id ?? this.id,
        channelId: channelId ?? this.channelId,
        authorId: authorId.present ? authorId.value : this.authorId,
        authorDisplayName: authorDisplayName.present
            ? authorDisplayName.value
            : this.authorDisplayName,
        seq: seq ?? this.seq,
        content: content ?? this.content,
        createdAt: createdAt ?? this.createdAt,
        editedAt: editedAt.present ? editedAt.value : this.editedAt,
        replyToId: replyToId.present ? replyToId.value : this.replyToId,
        forwardedMessageId: forwardedMessageId.present
            ? forwardedMessageId.value
            : this.forwardedMessageId,
        forwardedChannelId: forwardedChannelId.present
            ? forwardedChannelId.value
            : this.forwardedChannelId,
        forwardedAuthorId: forwardedAuthorId.present
            ? forwardedAuthorId.value
            : this.forwardedAuthorId,
        forwardedAuthorDisplayName: forwardedAuthorDisplayName.present
            ? forwardedAuthorDisplayName.value
            : this.forwardedAuthorDisplayName,
        forwardedAuthorAvatarUpdatedAt: forwardedAuthorAvatarUpdatedAt.present
            ? forwardedAuthorAvatarUpdatedAt.value
            : this.forwardedAuthorAvatarUpdatedAt,
        forwardedCreatedAt: forwardedCreatedAt.present
            ? forwardedCreatedAt.value
            : this.forwardedCreatedAt,
        forwardedContent: forwardedContent.present
            ? forwardedContent.value
            : this.forwardedContent,
        forwardedRemoved: forwardedRemoved ?? this.forwardedRemoved,
        linkPreviewsRemoved: linkPreviewsRemoved ?? this.linkPreviewsRemoved,
        mentionsMe: mentionsMe ?? this.mentionsMe,
        mentionUnsure: mentionUnsure ?? this.mentionUnsure,
        pending: pending ?? this.pending,
        failed: failed ?? this.failed,
        failureReason:
            failureReason.present ? failureReason.value : this.failureReason,
        gist: gist.present ? gist.value : this.gist,
        copiedMentions:
            copiedMentions.present ? copiedMentions.value : this.copiedMentions,
        forwardedMentions: forwardedMentions.present
            ? forwardedMentions.value
            : this.forwardedMentions,
        onDiscord: onDiscord ?? this.onDiscord,
        sentToDiscord:
            sentToDiscord.present ? sentToDiscord.value : this.sentToDiscord,
      );
  MessageRow copyWithCompanion(MessagesCompanion data) {
    return MessageRow(
      id: data.id.present ? data.id.value : this.id,
      channelId: data.channelId.present ? data.channelId.value : this.channelId,
      authorId: data.authorId.present ? data.authorId.value : this.authorId,
      authorDisplayName: data.authorDisplayName.present
          ? data.authorDisplayName.value
          : this.authorDisplayName,
      seq: data.seq.present ? data.seq.value : this.seq,
      content: data.content.present ? data.content.value : this.content,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      editedAt: data.editedAt.present ? data.editedAt.value : this.editedAt,
      replyToId: data.replyToId.present ? data.replyToId.value : this.replyToId,
      forwardedMessageId: data.forwardedMessageId.present
          ? data.forwardedMessageId.value
          : this.forwardedMessageId,
      forwardedChannelId: data.forwardedChannelId.present
          ? data.forwardedChannelId.value
          : this.forwardedChannelId,
      forwardedAuthorId: data.forwardedAuthorId.present
          ? data.forwardedAuthorId.value
          : this.forwardedAuthorId,
      forwardedAuthorDisplayName: data.forwardedAuthorDisplayName.present
          ? data.forwardedAuthorDisplayName.value
          : this.forwardedAuthorDisplayName,
      forwardedAuthorAvatarUpdatedAt:
          data.forwardedAuthorAvatarUpdatedAt.present
              ? data.forwardedAuthorAvatarUpdatedAt.value
              : this.forwardedAuthorAvatarUpdatedAt,
      forwardedCreatedAt: data.forwardedCreatedAt.present
          ? data.forwardedCreatedAt.value
          : this.forwardedCreatedAt,
      forwardedContent: data.forwardedContent.present
          ? data.forwardedContent.value
          : this.forwardedContent,
      forwardedRemoved: data.forwardedRemoved.present
          ? data.forwardedRemoved.value
          : this.forwardedRemoved,
      linkPreviewsRemoved: data.linkPreviewsRemoved.present
          ? data.linkPreviewsRemoved.value
          : this.linkPreviewsRemoved,
      mentionsMe:
          data.mentionsMe.present ? data.mentionsMe.value : this.mentionsMe,
      mentionUnsure: data.mentionUnsure.present
          ? data.mentionUnsure.value
          : this.mentionUnsure,
      pending: data.pending.present ? data.pending.value : this.pending,
      failed: data.failed.present ? data.failed.value : this.failed,
      failureReason: data.failureReason.present
          ? data.failureReason.value
          : this.failureReason,
      gist: data.gist.present ? data.gist.value : this.gist,
      copiedMentions: data.copiedMentions.present
          ? data.copiedMentions.value
          : this.copiedMentions,
      forwardedMentions: data.forwardedMentions.present
          ? data.forwardedMentions.value
          : this.forwardedMentions,
      onDiscord: data.onDiscord.present ? data.onDiscord.value : this.onDiscord,
      sentToDiscord: data.sentToDiscord.present
          ? data.sentToDiscord.value
          : this.sentToDiscord,
    );
  }

  @override
  String toString() {
    return (StringBuffer('MessageRow(')
          ..write('id: $id, ')
          ..write('channelId: $channelId, ')
          ..write('authorId: $authorId, ')
          ..write('authorDisplayName: $authorDisplayName, ')
          ..write('seq: $seq, ')
          ..write('content: $content, ')
          ..write('createdAt: $createdAt, ')
          ..write('editedAt: $editedAt, ')
          ..write('replyToId: $replyToId, ')
          ..write('forwardedMessageId: $forwardedMessageId, ')
          ..write('forwardedChannelId: $forwardedChannelId, ')
          ..write('forwardedAuthorId: $forwardedAuthorId, ')
          ..write('forwardedAuthorDisplayName: $forwardedAuthorDisplayName, ')
          ..write(
              'forwardedAuthorAvatarUpdatedAt: $forwardedAuthorAvatarUpdatedAt, ')
          ..write('forwardedCreatedAt: $forwardedCreatedAt, ')
          ..write('forwardedContent: $forwardedContent, ')
          ..write('forwardedRemoved: $forwardedRemoved, ')
          ..write('linkPreviewsRemoved: $linkPreviewsRemoved, ')
          ..write('mentionsMe: $mentionsMe, ')
          ..write('mentionUnsure: $mentionUnsure, ')
          ..write('pending: $pending, ')
          ..write('failed: $failed, ')
          ..write('failureReason: $failureReason, ')
          ..write('gist: $gist, ')
          ..write('copiedMentions: $copiedMentions, ')
          ..write('forwardedMentions: $forwardedMentions, ')
          ..write('onDiscord: $onDiscord, ')
          ..write('sentToDiscord: $sentToDiscord')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hashAll([
        id,
        channelId,
        authorId,
        authorDisplayName,
        seq,
        content,
        createdAt,
        editedAt,
        replyToId,
        forwardedMessageId,
        forwardedChannelId,
        forwardedAuthorId,
        forwardedAuthorDisplayName,
        forwardedAuthorAvatarUpdatedAt,
        forwardedCreatedAt,
        forwardedContent,
        forwardedRemoved,
        linkPreviewsRemoved,
        mentionsMe,
        mentionUnsure,
        pending,
        failed,
        failureReason,
        gist,
        copiedMentions,
        forwardedMentions,
        onDiscord,
        sentToDiscord
      ]);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MessageRow &&
          other.id == this.id &&
          other.channelId == this.channelId &&
          other.authorId == this.authorId &&
          other.authorDisplayName == this.authorDisplayName &&
          other.seq == this.seq &&
          other.content == this.content &&
          other.createdAt == this.createdAt &&
          other.editedAt == this.editedAt &&
          other.replyToId == this.replyToId &&
          other.forwardedMessageId == this.forwardedMessageId &&
          other.forwardedChannelId == this.forwardedChannelId &&
          other.forwardedAuthorId == this.forwardedAuthorId &&
          other.forwardedAuthorDisplayName == this.forwardedAuthorDisplayName &&
          other.forwardedAuthorAvatarUpdatedAt ==
              this.forwardedAuthorAvatarUpdatedAt &&
          other.forwardedCreatedAt == this.forwardedCreatedAt &&
          other.forwardedContent == this.forwardedContent &&
          other.forwardedRemoved == this.forwardedRemoved &&
          other.linkPreviewsRemoved == this.linkPreviewsRemoved &&
          other.mentionsMe == this.mentionsMe &&
          other.mentionUnsure == this.mentionUnsure &&
          other.pending == this.pending &&
          other.failed == this.failed &&
          other.failureReason == this.failureReason &&
          other.gist == this.gist &&
          other.copiedMentions == this.copiedMentions &&
          other.forwardedMentions == this.forwardedMentions &&
          other.onDiscord == this.onDiscord &&
          other.sentToDiscord == this.sentToDiscord);
}

class MessagesCompanion extends UpdateCompanion<MessageRow> {
  final Value<String> id;
  final Value<String> channelId;
  final Value<String?> authorId;
  final Value<String?> authorDisplayName;
  final Value<int> seq;
  final Value<String> content;
  final Value<int> createdAt;
  final Value<int?> editedAt;
  final Value<String?> replyToId;
  final Value<String?> forwardedMessageId;
  final Value<String?> forwardedChannelId;
  final Value<String?> forwardedAuthorId;
  final Value<String?> forwardedAuthorDisplayName;
  final Value<int?> forwardedAuthorAvatarUpdatedAt;
  final Value<int?> forwardedCreatedAt;
  final Value<String?> forwardedContent;
  final Value<bool> forwardedRemoved;
  final Value<bool> linkPreviewsRemoved;
  final Value<bool> mentionsMe;
  final Value<bool> mentionUnsure;
  final Value<bool> pending;
  final Value<bool> failed;
  final Value<String?> failureReason;
  final Value<String?> gist;
  final Value<String?> copiedMentions;
  final Value<String?> forwardedMentions;
  final Value<bool> onDiscord;
  final Value<DiscordReply?> sentToDiscord;
  final Value<int> rowid;
  const MessagesCompanion({
    this.id = const Value.absent(),
    this.channelId = const Value.absent(),
    this.authorId = const Value.absent(),
    this.authorDisplayName = const Value.absent(),
    this.seq = const Value.absent(),
    this.content = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.editedAt = const Value.absent(),
    this.replyToId = const Value.absent(),
    this.forwardedMessageId = const Value.absent(),
    this.forwardedChannelId = const Value.absent(),
    this.forwardedAuthorId = const Value.absent(),
    this.forwardedAuthorDisplayName = const Value.absent(),
    this.forwardedAuthorAvatarUpdatedAt = const Value.absent(),
    this.forwardedCreatedAt = const Value.absent(),
    this.forwardedContent = const Value.absent(),
    this.forwardedRemoved = const Value.absent(),
    this.linkPreviewsRemoved = const Value.absent(),
    this.mentionsMe = const Value.absent(),
    this.mentionUnsure = const Value.absent(),
    this.pending = const Value.absent(),
    this.failed = const Value.absent(),
    this.failureReason = const Value.absent(),
    this.gist = const Value.absent(),
    this.copiedMentions = const Value.absent(),
    this.forwardedMentions = const Value.absent(),
    this.onDiscord = const Value.absent(),
    this.sentToDiscord = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  MessagesCompanion.insert({
    required String id,
    required String channelId,
    this.authorId = const Value.absent(),
    this.authorDisplayName = const Value.absent(),
    this.seq = const Value.absent(),
    required String content,
    required int createdAt,
    this.editedAt = const Value.absent(),
    this.replyToId = const Value.absent(),
    this.forwardedMessageId = const Value.absent(),
    this.forwardedChannelId = const Value.absent(),
    this.forwardedAuthorId = const Value.absent(),
    this.forwardedAuthorDisplayName = const Value.absent(),
    this.forwardedAuthorAvatarUpdatedAt = const Value.absent(),
    this.forwardedCreatedAt = const Value.absent(),
    this.forwardedContent = const Value.absent(),
    this.forwardedRemoved = const Value.absent(),
    this.linkPreviewsRemoved = const Value.absent(),
    this.mentionsMe = const Value.absent(),
    this.mentionUnsure = const Value.absent(),
    this.pending = const Value.absent(),
    this.failed = const Value.absent(),
    this.failureReason = const Value.absent(),
    this.gist = const Value.absent(),
    this.copiedMentions = const Value.absent(),
    this.forwardedMentions = const Value.absent(),
    this.onDiscord = const Value.absent(),
    this.sentToDiscord = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : id = Value(id),
        channelId = Value(channelId),
        content = Value(content),
        createdAt = Value(createdAt);
  static Insertable<MessageRow> custom({
    Expression<String>? id,
    Expression<String>? channelId,
    Expression<String>? authorId,
    Expression<String>? authorDisplayName,
    Expression<int>? seq,
    Expression<String>? content,
    Expression<int>? createdAt,
    Expression<int>? editedAt,
    Expression<String>? replyToId,
    Expression<String>? forwardedMessageId,
    Expression<String>? forwardedChannelId,
    Expression<String>? forwardedAuthorId,
    Expression<String>? forwardedAuthorDisplayName,
    Expression<int>? forwardedAuthorAvatarUpdatedAt,
    Expression<int>? forwardedCreatedAt,
    Expression<String>? forwardedContent,
    Expression<bool>? forwardedRemoved,
    Expression<bool>? linkPreviewsRemoved,
    Expression<bool>? mentionsMe,
    Expression<bool>? mentionUnsure,
    Expression<bool>? pending,
    Expression<bool>? failed,
    Expression<String>? failureReason,
    Expression<String>? gist,
    Expression<String>? copiedMentions,
    Expression<String>? forwardedMentions,
    Expression<bool>? onDiscord,
    Expression<String>? sentToDiscord,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (channelId != null) 'channel_id': channelId,
      if (authorId != null) 'author_id': authorId,
      if (authorDisplayName != null) 'author_display_name': authorDisplayName,
      if (seq != null) 'seq': seq,
      if (content != null) 'content': content,
      if (createdAt != null) 'created_at': createdAt,
      if (editedAt != null) 'edited_at': editedAt,
      if (replyToId != null) 'reply_to_id': replyToId,
      if (forwardedMessageId != null)
        'forwarded_message_id': forwardedMessageId,
      if (forwardedChannelId != null)
        'forwarded_channel_id': forwardedChannelId,
      if (forwardedAuthorId != null) 'forwarded_author_id': forwardedAuthorId,
      if (forwardedAuthorDisplayName != null)
        'forwarded_author_display_name': forwardedAuthorDisplayName,
      if (forwardedAuthorAvatarUpdatedAt != null)
        'forwarded_author_avatar_updated_at': forwardedAuthorAvatarUpdatedAt,
      if (forwardedCreatedAt != null)
        'forwarded_created_at': forwardedCreatedAt,
      if (forwardedContent != null) 'forwarded_content': forwardedContent,
      if (forwardedRemoved != null) 'forwarded_removed': forwardedRemoved,
      if (linkPreviewsRemoved != null)
        'link_previews_removed': linkPreviewsRemoved,
      if (mentionsMe != null) 'mentions_me': mentionsMe,
      if (mentionUnsure != null) 'mention_unsure': mentionUnsure,
      if (pending != null) 'pending': pending,
      if (failed != null) 'failed': failed,
      if (failureReason != null) 'failure_reason': failureReason,
      if (gist != null) 'gist': gist,
      if (copiedMentions != null) 'copied_mentions': copiedMentions,
      if (forwardedMentions != null) 'forwarded_mentions': forwardedMentions,
      if (onDiscord != null) 'on_discord': onDiscord,
      if (sentToDiscord != null) 'sent_to_discord': sentToDiscord,
      if (rowid != null) 'rowid': rowid,
    });
  }

  MessagesCompanion copyWith(
      {Value<String>? id,
      Value<String>? channelId,
      Value<String?>? authorId,
      Value<String?>? authorDisplayName,
      Value<int>? seq,
      Value<String>? content,
      Value<int>? createdAt,
      Value<int?>? editedAt,
      Value<String?>? replyToId,
      Value<String?>? forwardedMessageId,
      Value<String?>? forwardedChannelId,
      Value<String?>? forwardedAuthorId,
      Value<String?>? forwardedAuthorDisplayName,
      Value<int?>? forwardedAuthorAvatarUpdatedAt,
      Value<int?>? forwardedCreatedAt,
      Value<String?>? forwardedContent,
      Value<bool>? forwardedRemoved,
      Value<bool>? linkPreviewsRemoved,
      Value<bool>? mentionsMe,
      Value<bool>? mentionUnsure,
      Value<bool>? pending,
      Value<bool>? failed,
      Value<String?>? failureReason,
      Value<String?>? gist,
      Value<String?>? copiedMentions,
      Value<String?>? forwardedMentions,
      Value<bool>? onDiscord,
      Value<DiscordReply?>? sentToDiscord,
      Value<int>? rowid}) {
    return MessagesCompanion(
      id: id ?? this.id,
      channelId: channelId ?? this.channelId,
      authorId: authorId ?? this.authorId,
      authorDisplayName: authorDisplayName ?? this.authorDisplayName,
      seq: seq ?? this.seq,
      content: content ?? this.content,
      createdAt: createdAt ?? this.createdAt,
      editedAt: editedAt ?? this.editedAt,
      replyToId: replyToId ?? this.replyToId,
      forwardedMessageId: forwardedMessageId ?? this.forwardedMessageId,
      forwardedChannelId: forwardedChannelId ?? this.forwardedChannelId,
      forwardedAuthorId: forwardedAuthorId ?? this.forwardedAuthorId,
      forwardedAuthorDisplayName:
          forwardedAuthorDisplayName ?? this.forwardedAuthorDisplayName,
      forwardedAuthorAvatarUpdatedAt:
          forwardedAuthorAvatarUpdatedAt ?? this.forwardedAuthorAvatarUpdatedAt,
      forwardedCreatedAt: forwardedCreatedAt ?? this.forwardedCreatedAt,
      forwardedContent: forwardedContent ?? this.forwardedContent,
      forwardedRemoved: forwardedRemoved ?? this.forwardedRemoved,
      linkPreviewsRemoved: linkPreviewsRemoved ?? this.linkPreviewsRemoved,
      mentionsMe: mentionsMe ?? this.mentionsMe,
      mentionUnsure: mentionUnsure ?? this.mentionUnsure,
      pending: pending ?? this.pending,
      failed: failed ?? this.failed,
      failureReason: failureReason ?? this.failureReason,
      gist: gist ?? this.gist,
      copiedMentions: copiedMentions ?? this.copiedMentions,
      forwardedMentions: forwardedMentions ?? this.forwardedMentions,
      onDiscord: onDiscord ?? this.onDiscord,
      sentToDiscord: sentToDiscord ?? this.sentToDiscord,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (channelId.present) {
      map['channel_id'] = Variable<String>(channelId.value);
    }
    if (authorId.present) {
      map['author_id'] = Variable<String>(authorId.value);
    }
    if (authorDisplayName.present) {
      map['author_display_name'] = Variable<String>(authorDisplayName.value);
    }
    if (seq.present) {
      map['seq'] = Variable<int>(seq.value);
    }
    if (content.present) {
      map['content'] = Variable<String>(content.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<int>(createdAt.value);
    }
    if (editedAt.present) {
      map['edited_at'] = Variable<int>(editedAt.value);
    }
    if (replyToId.present) {
      map['reply_to_id'] = Variable<String>(replyToId.value);
    }
    if (forwardedMessageId.present) {
      map['forwarded_message_id'] = Variable<String>(forwardedMessageId.value);
    }
    if (forwardedChannelId.present) {
      map['forwarded_channel_id'] = Variable<String>(forwardedChannelId.value);
    }
    if (forwardedAuthorId.present) {
      map['forwarded_author_id'] = Variable<String>(forwardedAuthorId.value);
    }
    if (forwardedAuthorDisplayName.present) {
      map['forwarded_author_display_name'] =
          Variable<String>(forwardedAuthorDisplayName.value);
    }
    if (forwardedAuthorAvatarUpdatedAt.present) {
      map['forwarded_author_avatar_updated_at'] =
          Variable<int>(forwardedAuthorAvatarUpdatedAt.value);
    }
    if (forwardedCreatedAt.present) {
      map['forwarded_created_at'] = Variable<int>(forwardedCreatedAt.value);
    }
    if (forwardedContent.present) {
      map['forwarded_content'] = Variable<String>(forwardedContent.value);
    }
    if (forwardedRemoved.present) {
      map['forwarded_removed'] = Variable<bool>(forwardedRemoved.value);
    }
    if (linkPreviewsRemoved.present) {
      map['link_previews_removed'] = Variable<bool>(linkPreviewsRemoved.value);
    }
    if (mentionsMe.present) {
      map['mentions_me'] = Variable<bool>(mentionsMe.value);
    }
    if (mentionUnsure.present) {
      map['mention_unsure'] = Variable<bool>(mentionUnsure.value);
    }
    if (pending.present) {
      map['pending'] = Variable<bool>(pending.value);
    }
    if (failed.present) {
      map['failed'] = Variable<bool>(failed.value);
    }
    if (failureReason.present) {
      map['failure_reason'] = Variable<String>(failureReason.value);
    }
    if (gist.present) {
      map['gist'] = Variable<String>(gist.value);
    }
    if (copiedMentions.present) {
      map['copied_mentions'] = Variable<String>(copiedMentions.value);
    }
    if (forwardedMentions.present) {
      map['forwarded_mentions'] = Variable<String>(forwardedMentions.value);
    }
    if (onDiscord.present) {
      map['on_discord'] = Variable<bool>(onDiscord.value);
    }
    if (sentToDiscord.present) {
      map['sent_to_discord'] = Variable<String>(
          $MessagesTable.$convertersentToDiscordn.toSql(sentToDiscord.value));
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('MessagesCompanion(')
          ..write('id: $id, ')
          ..write('channelId: $channelId, ')
          ..write('authorId: $authorId, ')
          ..write('authorDisplayName: $authorDisplayName, ')
          ..write('seq: $seq, ')
          ..write('content: $content, ')
          ..write('createdAt: $createdAt, ')
          ..write('editedAt: $editedAt, ')
          ..write('replyToId: $replyToId, ')
          ..write('forwardedMessageId: $forwardedMessageId, ')
          ..write('forwardedChannelId: $forwardedChannelId, ')
          ..write('forwardedAuthorId: $forwardedAuthorId, ')
          ..write('forwardedAuthorDisplayName: $forwardedAuthorDisplayName, ')
          ..write(
              'forwardedAuthorAvatarUpdatedAt: $forwardedAuthorAvatarUpdatedAt, ')
          ..write('forwardedCreatedAt: $forwardedCreatedAt, ')
          ..write('forwardedContent: $forwardedContent, ')
          ..write('forwardedRemoved: $forwardedRemoved, ')
          ..write('linkPreviewsRemoved: $linkPreviewsRemoved, ')
          ..write('mentionsMe: $mentionsMe, ')
          ..write('mentionUnsure: $mentionUnsure, ')
          ..write('pending: $pending, ')
          ..write('failed: $failed, ')
          ..write('failureReason: $failureReason, ')
          ..write('gist: $gist, ')
          ..write('copiedMentions: $copiedMentions, ')
          ..write('forwardedMentions: $forwardedMentions, ')
          ..write('onDiscord: $onDiscord, ')
          ..write('sentToDiscord: $sentToDiscord, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $ChannelCategoriesTable extends ChannelCategories
    with TableInfo<$ChannelCategoriesTable, ChannelCategoryRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ChannelCategoriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
      'id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
      'name', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _positionMeta =
      const VerificationMeta('position');
  @override
  late final GeneratedColumn<int> position = GeneratedColumn<int>(
      'position', aliasedName, false,
      type: DriftSqlType.int,
      requiredDuringInsert: false,
      defaultValue: const Constant(0));
  static const VerificationMeta _parentIdMeta =
      const VerificationMeta('parentId');
  @override
  late final GeneratedColumn<String> parentId = GeneratedColumn<String>(
      'parent_id', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  static const VerificationMeta _manageableMeta =
      const VerificationMeta('manageable');
  @override
  late final GeneratedColumn<bool> manageable = GeneratedColumn<bool>(
      'manageable', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('CHECK ("manageable" IN (0, 1))'));
  static const VerificationMeta _fileableMeta =
      const VerificationMeta('fileable');
  @override
  late final GeneratedColumn<bool> fileable = GeneratedColumn<bool>(
      'fileable', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints:
          GeneratedColumn.constraintIsAlways('CHECK ("fileable" IN (0, 1))'));
  @override
  List<GeneratedColumn> get $columns =>
      [id, name, position, parentId, manageable, fileable];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'channel_categories';
  @override
  VerificationContext validateIntegrity(Insertable<ChannelCategoryRow> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
          _nameMeta, name.isAcceptableOrUnknown(data['name']!, _nameMeta));
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('position')) {
      context.handle(_positionMeta,
          position.isAcceptableOrUnknown(data['position']!, _positionMeta));
    }
    if (data.containsKey('parent_id')) {
      context.handle(_parentIdMeta,
          parentId.isAcceptableOrUnknown(data['parent_id']!, _parentIdMeta));
    }
    if (data.containsKey('manageable')) {
      context.handle(
          _manageableMeta,
          manageable.isAcceptableOrUnknown(
              data['manageable']!, _manageableMeta));
    }
    if (data.containsKey('fileable')) {
      context.handle(_fileableMeta,
          fileable.isAcceptableOrUnknown(data['fileable']!, _fileableMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  ChannelCategoryRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ChannelCategoryRow(
      id: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}id'])!,
      name: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}name'])!,
      position: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}position'])!,
      parentId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}parent_id']),
      manageable: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}manageable']),
      fileable: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}fileable']),
    );
  }

  @override
  $ChannelCategoriesTable createAlias(String alias) {
    return $ChannelCategoriesTable(attachedDatabase, alias);
  }
}

class ChannelCategoryRow extends DataClass
    implements Insertable<ChannelCategoryRow> {
  final String id;
  final String name;

  /// Sort key among its siblings, lower first: the top-level categories, or
  /// one parent's sub-categories (decision 0120).
  final int position;

  /// The top-level category this one sits in, or null for a top-level one.
  final String? parentId;

  /// Whether this account may rename, move or delete it; false for a heading
  /// only, null before a listing said, read through `CategoryReach`.
  final bool? manageable;

  /// Whether this account may file a channel or sub-category under it; null as above.
  final bool? fileable;
  const ChannelCategoryRow(
      {required this.id,
      required this.name,
      required this.position,
      this.parentId,
      this.manageable,
      this.fileable});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['name'] = Variable<String>(name);
    map['position'] = Variable<int>(position);
    if (!nullToAbsent || parentId != null) {
      map['parent_id'] = Variable<String>(parentId);
    }
    if (!nullToAbsent || manageable != null) {
      map['manageable'] = Variable<bool>(manageable);
    }
    if (!nullToAbsent || fileable != null) {
      map['fileable'] = Variable<bool>(fileable);
    }
    return map;
  }

  ChannelCategoriesCompanion toCompanion(bool nullToAbsent) {
    return ChannelCategoriesCompanion(
      id: Value(id),
      name: Value(name),
      position: Value(position),
      parentId: parentId == null && nullToAbsent
          ? const Value.absent()
          : Value(parentId),
      manageable: manageable == null && nullToAbsent
          ? const Value.absent()
          : Value(manageable),
      fileable: fileable == null && nullToAbsent
          ? const Value.absent()
          : Value(fileable),
    );
  }

  factory ChannelCategoryRow.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ChannelCategoryRow(
      id: serializer.fromJson<String>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      position: serializer.fromJson<int>(json['position']),
      parentId: serializer.fromJson<String?>(json['parentId']),
      manageable: serializer.fromJson<bool?>(json['manageable']),
      fileable: serializer.fromJson<bool?>(json['fileable']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'name': serializer.toJson<String>(name),
      'position': serializer.toJson<int>(position),
      'parentId': serializer.toJson<String?>(parentId),
      'manageable': serializer.toJson<bool?>(manageable),
      'fileable': serializer.toJson<bool?>(fileable),
    };
  }

  ChannelCategoryRow copyWith(
          {String? id,
          String? name,
          int? position,
          Value<String?> parentId = const Value.absent(),
          Value<bool?> manageable = const Value.absent(),
          Value<bool?> fileable = const Value.absent()}) =>
      ChannelCategoryRow(
        id: id ?? this.id,
        name: name ?? this.name,
        position: position ?? this.position,
        parentId: parentId.present ? parentId.value : this.parentId,
        manageable: manageable.present ? manageable.value : this.manageable,
        fileable: fileable.present ? fileable.value : this.fileable,
      );
  ChannelCategoryRow copyWithCompanion(ChannelCategoriesCompanion data) {
    return ChannelCategoryRow(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      position: data.position.present ? data.position.value : this.position,
      parentId: data.parentId.present ? data.parentId.value : this.parentId,
      manageable:
          data.manageable.present ? data.manageable.value : this.manageable,
      fileable: data.fileable.present ? data.fileable.value : this.fileable,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ChannelCategoryRow(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('position: $position, ')
          ..write('parentId: $parentId, ')
          ..write('manageable: $manageable, ')
          ..write('fileable: $fileable')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, name, position, parentId, manageable, fileable);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ChannelCategoryRow &&
          other.id == this.id &&
          other.name == this.name &&
          other.position == this.position &&
          other.parentId == this.parentId &&
          other.manageable == this.manageable &&
          other.fileable == this.fileable);
}

class ChannelCategoriesCompanion extends UpdateCompanion<ChannelCategoryRow> {
  final Value<String> id;
  final Value<String> name;
  final Value<int> position;
  final Value<String?> parentId;
  final Value<bool?> manageable;
  final Value<bool?> fileable;
  final Value<int> rowid;
  const ChannelCategoriesCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.position = const Value.absent(),
    this.parentId = const Value.absent(),
    this.manageable = const Value.absent(),
    this.fileable = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ChannelCategoriesCompanion.insert({
    required String id,
    required String name,
    this.position = const Value.absent(),
    this.parentId = const Value.absent(),
    this.manageable = const Value.absent(),
    this.fileable = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : id = Value(id),
        name = Value(name);
  static Insertable<ChannelCategoryRow> custom({
    Expression<String>? id,
    Expression<String>? name,
    Expression<int>? position,
    Expression<String>? parentId,
    Expression<bool>? manageable,
    Expression<bool>? fileable,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (position != null) 'position': position,
      if (parentId != null) 'parent_id': parentId,
      if (manageable != null) 'manageable': manageable,
      if (fileable != null) 'fileable': fileable,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ChannelCategoriesCompanion copyWith(
      {Value<String>? id,
      Value<String>? name,
      Value<int>? position,
      Value<String?>? parentId,
      Value<bool?>? manageable,
      Value<bool?>? fileable,
      Value<int>? rowid}) {
    return ChannelCategoriesCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      position: position ?? this.position,
      parentId: parentId ?? this.parentId,
      manageable: manageable ?? this.manageable,
      fileable: fileable ?? this.fileable,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (position.present) {
      map['position'] = Variable<int>(position.value);
    }
    if (parentId.present) {
      map['parent_id'] = Variable<String>(parentId.value);
    }
    if (manageable.present) {
      map['manageable'] = Variable<bool>(manageable.value);
    }
    if (fileable.present) {
      map['fileable'] = Variable<bool>(fileable.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ChannelCategoriesCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('position: $position, ')
          ..write('parentId: $parentId, ')
          ..write('manageable: $manageable, ')
          ..write('fileable: $fileable, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $ChannelDraftsTable extends ChannelDrafts
    with TableInfo<$ChannelDraftsTable, ChannelDraftRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ChannelDraftsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _channelIdMeta =
      const VerificationMeta('channelId');
  @override
  late final GeneratedColumn<String> channelId = GeneratedColumn<String>(
      'channel_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _bodyMeta = const VerificationMeta('body');
  @override
  late final GeneratedColumn<String> body = GeneratedColumn<String>(
      'body', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _updatedAtMeta =
      const VerificationMeta('updatedAt');
  @override
  late final GeneratedColumn<int> updatedAt = GeneratedColumn<int>(
      'updated_at', aliasedName, false,
      type: DriftSqlType.int, requiredDuringInsert: true);
  @override
  List<GeneratedColumn> get $columns => [channelId, body, updatedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'channel_drafts';
  @override
  VerificationContext validateIntegrity(Insertable<ChannelDraftRow> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('channel_id')) {
      context.handle(_channelIdMeta,
          channelId.isAcceptableOrUnknown(data['channel_id']!, _channelIdMeta));
    } else if (isInserting) {
      context.missing(_channelIdMeta);
    }
    if (data.containsKey('body')) {
      context.handle(
          _bodyMeta, body.isAcceptableOrUnknown(data['body']!, _bodyMeta));
    } else if (isInserting) {
      context.missing(_bodyMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(_updatedAtMeta,
          updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta));
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {channelId};
  @override
  ChannelDraftRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ChannelDraftRow(
      channelId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}channel_id'])!,
      body: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}body'])!,
      updatedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}updated_at'])!,
    );
  }

  @override
  $ChannelDraftsTable createAlias(String alias) {
    return $ChannelDraftsTable(attachedDatabase, alias);
  }
}

class ChannelDraftRow extends DataClass implements Insertable<ChannelDraftRow> {
  final String channelId;

  /// Never empty. An empty draft and no draft have to read the same way, so the
  /// controller deletes the row rather than storing a blank one.
  ///
  /// Named `body` rather than `text`: a column called `text` shadows drift's own
  /// `text()` builder, so the getter recursively returns itself and the analyzer
  /// is the only thing that catches it.
  final String body;

  /// When it was last typed, so a future "you have unsent drafts" surface can
  /// order them without another migration. Nothing reads it yet.
  final int updatedAt;
  const ChannelDraftRow(
      {required this.channelId, required this.body, required this.updatedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['channel_id'] = Variable<String>(channelId);
    map['body'] = Variable<String>(body);
    map['updated_at'] = Variable<int>(updatedAt);
    return map;
  }

  ChannelDraftsCompanion toCompanion(bool nullToAbsent) {
    return ChannelDraftsCompanion(
      channelId: Value(channelId),
      body: Value(body),
      updatedAt: Value(updatedAt),
    );
  }

  factory ChannelDraftRow.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ChannelDraftRow(
      channelId: serializer.fromJson<String>(json['channelId']),
      body: serializer.fromJson<String>(json['body']),
      updatedAt: serializer.fromJson<int>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'channelId': serializer.toJson<String>(channelId),
      'body': serializer.toJson<String>(body),
      'updatedAt': serializer.toJson<int>(updatedAt),
    };
  }

  ChannelDraftRow copyWith({String? channelId, String? body, int? updatedAt}) =>
      ChannelDraftRow(
        channelId: channelId ?? this.channelId,
        body: body ?? this.body,
        updatedAt: updatedAt ?? this.updatedAt,
      );
  ChannelDraftRow copyWithCompanion(ChannelDraftsCompanion data) {
    return ChannelDraftRow(
      channelId: data.channelId.present ? data.channelId.value : this.channelId,
      body: data.body.present ? data.body.value : this.body,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ChannelDraftRow(')
          ..write('channelId: $channelId, ')
          ..write('body: $body, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(channelId, body, updatedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ChannelDraftRow &&
          other.channelId == this.channelId &&
          other.body == this.body &&
          other.updatedAt == this.updatedAt);
}

class ChannelDraftsCompanion extends UpdateCompanion<ChannelDraftRow> {
  final Value<String> channelId;
  final Value<String> body;
  final Value<int> updatedAt;
  final Value<int> rowid;
  const ChannelDraftsCompanion({
    this.channelId = const Value.absent(),
    this.body = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ChannelDraftsCompanion.insert({
    required String channelId,
    required String body,
    required int updatedAt,
    this.rowid = const Value.absent(),
  })  : channelId = Value(channelId),
        body = Value(body),
        updatedAt = Value(updatedAt);
  static Insertable<ChannelDraftRow> custom({
    Expression<String>? channelId,
    Expression<String>? body,
    Expression<int>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (channelId != null) 'channel_id': channelId,
      if (body != null) 'body': body,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ChannelDraftsCompanion copyWith(
      {Value<String>? channelId,
      Value<String>? body,
      Value<int>? updatedAt,
      Value<int>? rowid}) {
    return ChannelDraftsCompanion(
      channelId: channelId ?? this.channelId,
      body: body ?? this.body,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (channelId.present) {
      map['channel_id'] = Variable<String>(channelId.value);
    }
    if (body.present) {
      map['body'] = Variable<String>(body.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<int>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ChannelDraftsCompanion(')
          ..write('channelId: $channelId, ')
          ..write('body: $body, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $PendingAttachmentsTable extends PendingAttachments
    with TableInfo<$PendingAttachmentsTable, PendingAttachmentRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $PendingAttachmentsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _messageIdMeta =
      const VerificationMeta('messageId');
  @override
  late final GeneratedColumn<String> messageId = GeneratedColumn<String>(
      'message_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  @override
  late final GeneratedColumnWithTypeConverter<List<String>, String>
      attachmentIds = GeneratedColumn<String>(
              'attachment_ids', aliasedName, false,
              type: DriftSqlType.string, requiredDuringInsert: true)
          .withConverter<List<String>>(
              $PendingAttachmentsTable.$converterattachmentIds);
  static const VerificationMeta _mentionReplyMeta =
      const VerificationMeta('mentionReply');
  @override
  late final GeneratedColumn<bool> mentionReply = GeneratedColumn<bool>(
      'mention_reply', aliasedName, true,
      type: DriftSqlType.bool,
      requiredDuringInsert: false,
      defaultConstraints: GeneratedColumn.constraintIsAlways(
          'CHECK ("mention_reply" IN (0, 1))'));
  static const VerificationMeta _attachmentInfoMeta =
      const VerificationMeta('attachmentInfo');
  @override
  late final GeneratedColumn<String> attachmentInfo = GeneratedColumn<String>(
      'attachment_info', aliasedName, true,
      type: DriftSqlType.string, requiredDuringInsert: false);
  @override
  List<GeneratedColumn> get $columns =>
      [messageId, attachmentIds, mentionReply, attachmentInfo];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'pending_attachments';
  @override
  VerificationContext validateIntegrity(
      Insertable<PendingAttachmentRow> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('message_id')) {
      context.handle(_messageIdMeta,
          messageId.isAcceptableOrUnknown(data['message_id']!, _messageIdMeta));
    } else if (isInserting) {
      context.missing(_messageIdMeta);
    }
    if (data.containsKey('mention_reply')) {
      context.handle(
          _mentionReplyMeta,
          mentionReply.isAcceptableOrUnknown(
              data['mention_reply']!, _mentionReplyMeta));
    }
    if (data.containsKey('attachment_info')) {
      context.handle(
          _attachmentInfoMeta,
          attachmentInfo.isAcceptableOrUnknown(
              data['attachment_info']!, _attachmentInfoMeta));
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {messageId};
  @override
  PendingAttachmentRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return PendingAttachmentRow(
      messageId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}message_id'])!,
      attachmentIds: $PendingAttachmentsTable.$converterattachmentIds.fromSql(
          attachedDatabase.typeMapping.read(
              DriftSqlType.string, data['${effectivePrefix}attachment_ids'])!),
      mentionReply: attachedDatabase.typeMapping
          .read(DriftSqlType.bool, data['${effectivePrefix}mention_reply']),
      attachmentInfo: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}attachment_info']),
    );
  }

  @override
  $PendingAttachmentsTable createAlias(String alias) {
    return $PendingAttachmentsTable(attachedDatabase, alias);
  }

  static TypeConverter<List<String>, String> $converterattachmentIds =
      const AttachmentIdList();
}

class PendingAttachmentRow extends DataClass
    implements Insertable<PendingAttachmentRow> {
  final String messageId;

  /// The ids in the order they were staged, stored as a JSON array.
  final List<String> attachmentIds;

  /// False when a queued reply opted out of mentioning its author, so a retry
  /// honours the choice. Null for every send that has nothing to remember.
  final bool? mentionReply;

  /// What each staged file was called, its type and size, as a JSON array, so
  /// Edit can rebuild the chips. Null for rows written before it existed.
  final String? attachmentInfo;
  const PendingAttachmentRow(
      {required this.messageId,
      required this.attachmentIds,
      this.mentionReply,
      this.attachmentInfo});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['message_id'] = Variable<String>(messageId);
    {
      map['attachment_ids'] = Variable<String>($PendingAttachmentsTable
          .$converterattachmentIds
          .toSql(attachmentIds));
    }
    if (!nullToAbsent || mentionReply != null) {
      map['mention_reply'] = Variable<bool>(mentionReply);
    }
    if (!nullToAbsent || attachmentInfo != null) {
      map['attachment_info'] = Variable<String>(attachmentInfo);
    }
    return map;
  }

  PendingAttachmentsCompanion toCompanion(bool nullToAbsent) {
    return PendingAttachmentsCompanion(
      messageId: Value(messageId),
      attachmentIds: Value(attachmentIds),
      mentionReply: mentionReply == null && nullToAbsent
          ? const Value.absent()
          : Value(mentionReply),
      attachmentInfo: attachmentInfo == null && nullToAbsent
          ? const Value.absent()
          : Value(attachmentInfo),
    );
  }

  factory PendingAttachmentRow.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return PendingAttachmentRow(
      messageId: serializer.fromJson<String>(json['messageId']),
      attachmentIds: serializer.fromJson<List<String>>(json['attachmentIds']),
      mentionReply: serializer.fromJson<bool?>(json['mentionReply']),
      attachmentInfo: serializer.fromJson<String?>(json['attachmentInfo']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'messageId': serializer.toJson<String>(messageId),
      'attachmentIds': serializer.toJson<List<String>>(attachmentIds),
      'mentionReply': serializer.toJson<bool?>(mentionReply),
      'attachmentInfo': serializer.toJson<String?>(attachmentInfo),
    };
  }

  PendingAttachmentRow copyWith(
          {String? messageId,
          List<String>? attachmentIds,
          Value<bool?> mentionReply = const Value.absent(),
          Value<String?> attachmentInfo = const Value.absent()}) =>
      PendingAttachmentRow(
        messageId: messageId ?? this.messageId,
        attachmentIds: attachmentIds ?? this.attachmentIds,
        mentionReply:
            mentionReply.present ? mentionReply.value : this.mentionReply,
        attachmentInfo:
            attachmentInfo.present ? attachmentInfo.value : this.attachmentInfo,
      );
  PendingAttachmentRow copyWithCompanion(PendingAttachmentsCompanion data) {
    return PendingAttachmentRow(
      messageId: data.messageId.present ? data.messageId.value : this.messageId,
      attachmentIds: data.attachmentIds.present
          ? data.attachmentIds.value
          : this.attachmentIds,
      mentionReply: data.mentionReply.present
          ? data.mentionReply.value
          : this.mentionReply,
      attachmentInfo: data.attachmentInfo.present
          ? data.attachmentInfo.value
          : this.attachmentInfo,
    );
  }

  @override
  String toString() {
    return (StringBuffer('PendingAttachmentRow(')
          ..write('messageId: $messageId, ')
          ..write('attachmentIds: $attachmentIds, ')
          ..write('mentionReply: $mentionReply, ')
          ..write('attachmentInfo: $attachmentInfo')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(messageId, attachmentIds, mentionReply, attachmentInfo);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PendingAttachmentRow &&
          other.messageId == this.messageId &&
          other.attachmentIds == this.attachmentIds &&
          other.mentionReply == this.mentionReply &&
          other.attachmentInfo == this.attachmentInfo);
}

class PendingAttachmentsCompanion
    extends UpdateCompanion<PendingAttachmentRow> {
  final Value<String> messageId;
  final Value<List<String>> attachmentIds;
  final Value<bool?> mentionReply;
  final Value<String?> attachmentInfo;
  final Value<int> rowid;
  const PendingAttachmentsCompanion({
    this.messageId = const Value.absent(),
    this.attachmentIds = const Value.absent(),
    this.mentionReply = const Value.absent(),
    this.attachmentInfo = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  PendingAttachmentsCompanion.insert({
    required String messageId,
    required List<String> attachmentIds,
    this.mentionReply = const Value.absent(),
    this.attachmentInfo = const Value.absent(),
    this.rowid = const Value.absent(),
  })  : messageId = Value(messageId),
        attachmentIds = Value(attachmentIds);
  static Insertable<PendingAttachmentRow> custom({
    Expression<String>? messageId,
    Expression<String>? attachmentIds,
    Expression<bool>? mentionReply,
    Expression<String>? attachmentInfo,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (messageId != null) 'message_id': messageId,
      if (attachmentIds != null) 'attachment_ids': attachmentIds,
      if (mentionReply != null) 'mention_reply': mentionReply,
      if (attachmentInfo != null) 'attachment_info': attachmentInfo,
      if (rowid != null) 'rowid': rowid,
    });
  }

  PendingAttachmentsCompanion copyWith(
      {Value<String>? messageId,
      Value<List<String>>? attachmentIds,
      Value<bool?>? mentionReply,
      Value<String?>? attachmentInfo,
      Value<int>? rowid}) {
    return PendingAttachmentsCompanion(
      messageId: messageId ?? this.messageId,
      attachmentIds: attachmentIds ?? this.attachmentIds,
      mentionReply: mentionReply ?? this.mentionReply,
      attachmentInfo: attachmentInfo ?? this.attachmentInfo,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (messageId.present) {
      map['message_id'] = Variable<String>(messageId.value);
    }
    if (attachmentIds.present) {
      map['attachment_ids'] = Variable<String>($PendingAttachmentsTable
          .$converterattachmentIds
          .toSql(attachmentIds.value));
    }
    if (mentionReply.present) {
      map['mention_reply'] = Variable<bool>(mentionReply.value);
    }
    if (attachmentInfo.present) {
      map['attachment_info'] = Variable<String>(attachmentInfo.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('PendingAttachmentsCompanion(')
          ..write('messageId: $messageId, ')
          ..write('attachmentIds: $attachmentIds, ')
          ..write('mentionReply: $mentionReply, ')
          ..write('attachmentInfo: $attachmentInfo, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $CanvasPersonalLayoutsTable extends CanvasPersonalLayouts
    with TableInfo<$CanvasPersonalLayoutsTable, CanvasPersonalLayoutRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $CanvasPersonalLayoutsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _channelIdMeta =
      const VerificationMeta('channelId');
  @override
  late final GeneratedColumn<String> channelId = GeneratedColumn<String>(
      'channel_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _layoutMeta = const VerificationMeta('layout');
  @override
  late final GeneratedColumn<String> layout = GeneratedColumn<String>(
      'layout', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _updatedAtMeta =
      const VerificationMeta('updatedAt');
  @override
  late final GeneratedColumn<int> updatedAt = GeneratedColumn<int>(
      'updated_at', aliasedName, false,
      type: DriftSqlType.int, requiredDuringInsert: true);
  @override
  List<GeneratedColumn> get $columns => [channelId, layout, updatedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'canvas_personal_layouts';
  @override
  VerificationContext validateIntegrity(
      Insertable<CanvasPersonalLayoutRow> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('channel_id')) {
      context.handle(_channelIdMeta,
          channelId.isAcceptableOrUnknown(data['channel_id']!, _channelIdMeta));
    } else if (isInserting) {
      context.missing(_channelIdMeta);
    }
    if (data.containsKey('layout')) {
      context.handle(_layoutMeta,
          layout.isAcceptableOrUnknown(data['layout']!, _layoutMeta));
    } else if (isInserting) {
      context.missing(_layoutMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(_updatedAtMeta,
          updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta));
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {channelId};
  @override
  CanvasPersonalLayoutRow map(Map<String, dynamic> data,
      {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return CanvasPersonalLayoutRow(
      channelId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}channel_id'])!,
      layout: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}layout'])!,
      updatedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}updated_at'])!,
    );
  }

  @override
  $CanvasPersonalLayoutsTable createAlias(String alias) {
    return $CanvasPersonalLayoutsTable(attachedDatabase, alias);
  }
}

class CanvasPersonalLayoutRow extends DataClass
    implements Insertable<CanvasPersonalLayoutRow> {
  final String channelId;

  /// The layout as the voice canvas encodes it; this package never reads it.
  final String layout;

  /// Orders rows so the oldest go first when the table is capped.
  final int updatedAt;
  const CanvasPersonalLayoutRow(
      {required this.channelId, required this.layout, required this.updatedAt});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['channel_id'] = Variable<String>(channelId);
    map['layout'] = Variable<String>(layout);
    map['updated_at'] = Variable<int>(updatedAt);
    return map;
  }

  CanvasPersonalLayoutsCompanion toCompanion(bool nullToAbsent) {
    return CanvasPersonalLayoutsCompanion(
      channelId: Value(channelId),
      layout: Value(layout),
      updatedAt: Value(updatedAt),
    );
  }

  factory CanvasPersonalLayoutRow.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return CanvasPersonalLayoutRow(
      channelId: serializer.fromJson<String>(json['channelId']),
      layout: serializer.fromJson<String>(json['layout']),
      updatedAt: serializer.fromJson<int>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'channelId': serializer.toJson<String>(channelId),
      'layout': serializer.toJson<String>(layout),
      'updatedAt': serializer.toJson<int>(updatedAt),
    };
  }

  CanvasPersonalLayoutRow copyWith(
          {String? channelId, String? layout, int? updatedAt}) =>
      CanvasPersonalLayoutRow(
        channelId: channelId ?? this.channelId,
        layout: layout ?? this.layout,
        updatedAt: updatedAt ?? this.updatedAt,
      );
  CanvasPersonalLayoutRow copyWithCompanion(
      CanvasPersonalLayoutsCompanion data) {
    return CanvasPersonalLayoutRow(
      channelId: data.channelId.present ? data.channelId.value : this.channelId,
      layout: data.layout.present ? data.layout.value : this.layout,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('CanvasPersonalLayoutRow(')
          ..write('channelId: $channelId, ')
          ..write('layout: $layout, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(channelId, layout, updatedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is CanvasPersonalLayoutRow &&
          other.channelId == this.channelId &&
          other.layout == this.layout &&
          other.updatedAt == this.updatedAt);
}

class CanvasPersonalLayoutsCompanion
    extends UpdateCompanion<CanvasPersonalLayoutRow> {
  final Value<String> channelId;
  final Value<String> layout;
  final Value<int> updatedAt;
  final Value<int> rowid;
  const CanvasPersonalLayoutsCompanion({
    this.channelId = const Value.absent(),
    this.layout = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  CanvasPersonalLayoutsCompanion.insert({
    required String channelId,
    required String layout,
    required int updatedAt,
    this.rowid = const Value.absent(),
  })  : channelId = Value(channelId),
        layout = Value(layout),
        updatedAt = Value(updatedAt);
  static Insertable<CanvasPersonalLayoutRow> custom({
    Expression<String>? channelId,
    Expression<String>? layout,
    Expression<int>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (channelId != null) 'channel_id': channelId,
      if (layout != null) 'layout': layout,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  CanvasPersonalLayoutsCompanion copyWith(
      {Value<String>? channelId,
      Value<String>? layout,
      Value<int>? updatedAt,
      Value<int>? rowid}) {
    return CanvasPersonalLayoutsCompanion(
      channelId: channelId ?? this.channelId,
      layout: layout ?? this.layout,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (channelId.present) {
      map['channel_id'] = Variable<String>(channelId.value);
    }
    if (layout.present) {
      map['layout'] = Variable<String>(layout.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<int>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('CanvasPersonalLayoutsCompanion(')
          ..write('channelId: $channelId, ')
          ..write('layout: $layout, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $StoreOwnersTable extends StoreOwners
    with TableInfo<$StoreOwnersTable, StoreOwnerRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $StoreOwnersTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _slotMeta = const VerificationMeta('slot');
  @override
  late final GeneratedColumn<int> slot = GeneratedColumn<int>(
      'slot', aliasedName, false,
      type: DriftSqlType.int, requiredDuringInsert: false);
  static const VerificationMeta _userIdMeta = const VerificationMeta('userId');
  @override
  late final GeneratedColumn<String> userId = GeneratedColumn<String>(
      'user_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  @override
  List<GeneratedColumn> get $columns => [slot, userId];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'store_owners';
  @override
  VerificationContext validateIntegrity(Insertable<StoreOwnerRow> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('slot')) {
      context.handle(
          _slotMeta, slot.isAcceptableOrUnknown(data['slot']!, _slotMeta));
    }
    if (data.containsKey('user_id')) {
      context.handle(_userIdMeta,
          userId.isAcceptableOrUnknown(data['user_id']!, _userIdMeta));
    } else if (isInserting) {
      context.missing(_userIdMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {slot};
  @override
  StoreOwnerRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return StoreOwnerRow(
      slot: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}slot'])!,
      userId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}user_id'])!,
    );
  }

  @override
  $StoreOwnersTable createAlias(String alias) {
    return $StoreOwnersTable(attachedDatabase, alias);
  }
}

class StoreOwnerRow extends DataClass implements Insertable<StoreOwnerRow> {
  /// Always 0, so there is never a second row.
  final int slot;
  final String userId;
  const StoreOwnerRow({required this.slot, required this.userId});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['slot'] = Variable<int>(slot);
    map['user_id'] = Variable<String>(userId);
    return map;
  }

  StoreOwnersCompanion toCompanion(bool nullToAbsent) {
    return StoreOwnersCompanion(
      slot: Value(slot),
      userId: Value(userId),
    );
  }

  factory StoreOwnerRow.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return StoreOwnerRow(
      slot: serializer.fromJson<int>(json['slot']),
      userId: serializer.fromJson<String>(json['userId']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'slot': serializer.toJson<int>(slot),
      'userId': serializer.toJson<String>(userId),
    };
  }

  StoreOwnerRow copyWith({int? slot, String? userId}) => StoreOwnerRow(
        slot: slot ?? this.slot,
        userId: userId ?? this.userId,
      );
  StoreOwnerRow copyWithCompanion(StoreOwnersCompanion data) {
    return StoreOwnerRow(
      slot: data.slot.present ? data.slot.value : this.slot,
      userId: data.userId.present ? data.userId.value : this.userId,
    );
  }

  @override
  String toString() {
    return (StringBuffer('StoreOwnerRow(')
          ..write('slot: $slot, ')
          ..write('userId: $userId')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(slot, userId);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StoreOwnerRow &&
          other.slot == this.slot &&
          other.userId == this.userId);
}

class StoreOwnersCompanion extends UpdateCompanion<StoreOwnerRow> {
  final Value<int> slot;
  final Value<String> userId;
  const StoreOwnersCompanion({
    this.slot = const Value.absent(),
    this.userId = const Value.absent(),
  });
  StoreOwnersCompanion.insert({
    this.slot = const Value.absent(),
    required String userId,
  }) : userId = Value(userId);
  static Insertable<StoreOwnerRow> custom({
    Expression<int>? slot,
    Expression<String>? userId,
  }) {
    return RawValuesInsertable({
      if (slot != null) 'slot': slot,
      if (userId != null) 'user_id': userId,
    });
  }

  StoreOwnersCompanion copyWith({Value<int>? slot, Value<String>? userId}) {
    return StoreOwnersCompanion(
      slot: slot ?? this.slot,
      userId: userId ?? this.userId,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (slot.present) {
      map['slot'] = Variable<int>(slot.value);
    }
    if (userId.present) {
      map['user_id'] = Variable<String>(userId.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('StoreOwnersCompanion(')
          ..write('slot: $slot, ')
          ..write('userId: $userId')
          ..write(')'))
        .toString();
  }
}

class $SavedCopiesTable extends SavedCopies
    with TableInfo<$SavedCopiesTable, SavedCopyRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $SavedCopiesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _messageIdMeta =
      const VerificationMeta('messageId');
  @override
  late final GeneratedColumn<String> messageId = GeneratedColumn<String>(
      'message_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _channelIdMeta =
      const VerificationMeta('channelId');
  @override
  late final GeneratedColumn<String> channelId = GeneratedColumn<String>(
      'channel_id', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  static const VerificationMeta _savedAtMeta =
      const VerificationMeta('savedAt');
  @override
  late final GeneratedColumn<int> savedAt = GeneratedColumn<int>(
      'saved_at', aliasedName, false,
      type: DriftSqlType.int, requiredDuringInsert: true);
  static const VerificationMeta _bodyMeta = const VerificationMeta('body');
  @override
  late final GeneratedColumn<String> body = GeneratedColumn<String>(
      'body', aliasedName, false,
      type: DriftSqlType.string, requiredDuringInsert: true);
  @override
  List<GeneratedColumn> get $columns => [messageId, channelId, savedAt, body];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'saved_copies';
  @override
  VerificationContext validateIntegrity(Insertable<SavedCopyRow> instance,
      {bool isInserting = false}) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('message_id')) {
      context.handle(_messageIdMeta,
          messageId.isAcceptableOrUnknown(data['message_id']!, _messageIdMeta));
    } else if (isInserting) {
      context.missing(_messageIdMeta);
    }
    if (data.containsKey('channel_id')) {
      context.handle(_channelIdMeta,
          channelId.isAcceptableOrUnknown(data['channel_id']!, _channelIdMeta));
    } else if (isInserting) {
      context.missing(_channelIdMeta);
    }
    if (data.containsKey('saved_at')) {
      context.handle(_savedAtMeta,
          savedAt.isAcceptableOrUnknown(data['saved_at']!, _savedAtMeta));
    } else if (isInserting) {
      context.missing(_savedAtMeta);
    }
    if (data.containsKey('body')) {
      context.handle(
          _bodyMeta, body.isAcceptableOrUnknown(data['body']!, _bodyMeta));
    } else if (isInserting) {
      context.missing(_bodyMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {messageId};
  @override
  SavedCopyRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return SavedCopyRow(
      messageId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}message_id'])!,
      channelId: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}channel_id'])!,
      savedAt: attachedDatabase.typeMapping
          .read(DriftSqlType.int, data['${effectivePrefix}saved_at'])!,
      body: attachedDatabase.typeMapping
          .read(DriftSqlType.string, data['${effectivePrefix}body'])!,
    );
  }

  @override
  $SavedCopiesTable createAlias(String alias) {
    return $SavedCopiesTable(attachedDatabase, alias);
  }
}

class SavedCopyRow extends DataClass implements Insertable<SavedCopyRow> {
  final String messageId;
  final String channelId;

  /// Orders the list, newest save first.
  final int savedAt;

  /// The server's own JSON for the entry.
  final String body;
  const SavedCopyRow(
      {required this.messageId,
      required this.channelId,
      required this.savedAt,
      required this.body});
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['message_id'] = Variable<String>(messageId);
    map['channel_id'] = Variable<String>(channelId);
    map['saved_at'] = Variable<int>(savedAt);
    map['body'] = Variable<String>(body);
    return map;
  }

  SavedCopiesCompanion toCompanion(bool nullToAbsent) {
    return SavedCopiesCompanion(
      messageId: Value(messageId),
      channelId: Value(channelId),
      savedAt: Value(savedAt),
      body: Value(body),
    );
  }

  factory SavedCopyRow.fromJson(Map<String, dynamic> json,
      {ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return SavedCopyRow(
      messageId: serializer.fromJson<String>(json['messageId']),
      channelId: serializer.fromJson<String>(json['channelId']),
      savedAt: serializer.fromJson<int>(json['savedAt']),
      body: serializer.fromJson<String>(json['body']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'messageId': serializer.toJson<String>(messageId),
      'channelId': serializer.toJson<String>(channelId),
      'savedAt': serializer.toJson<int>(savedAt),
      'body': serializer.toJson<String>(body),
    };
  }

  SavedCopyRow copyWith(
          {String? messageId, String? channelId, int? savedAt, String? body}) =>
      SavedCopyRow(
        messageId: messageId ?? this.messageId,
        channelId: channelId ?? this.channelId,
        savedAt: savedAt ?? this.savedAt,
        body: body ?? this.body,
      );
  SavedCopyRow copyWithCompanion(SavedCopiesCompanion data) {
    return SavedCopyRow(
      messageId: data.messageId.present ? data.messageId.value : this.messageId,
      channelId: data.channelId.present ? data.channelId.value : this.channelId,
      savedAt: data.savedAt.present ? data.savedAt.value : this.savedAt,
      body: data.body.present ? data.body.value : this.body,
    );
  }

  @override
  String toString() {
    return (StringBuffer('SavedCopyRow(')
          ..write('messageId: $messageId, ')
          ..write('channelId: $channelId, ')
          ..write('savedAt: $savedAt, ')
          ..write('body: $body')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(messageId, channelId, savedAt, body);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SavedCopyRow &&
          other.messageId == this.messageId &&
          other.channelId == this.channelId &&
          other.savedAt == this.savedAt &&
          other.body == this.body);
}

class SavedCopiesCompanion extends UpdateCompanion<SavedCopyRow> {
  final Value<String> messageId;
  final Value<String> channelId;
  final Value<int> savedAt;
  final Value<String> body;
  final Value<int> rowid;
  const SavedCopiesCompanion({
    this.messageId = const Value.absent(),
    this.channelId = const Value.absent(),
    this.savedAt = const Value.absent(),
    this.body = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  SavedCopiesCompanion.insert({
    required String messageId,
    required String channelId,
    required int savedAt,
    required String body,
    this.rowid = const Value.absent(),
  })  : messageId = Value(messageId),
        channelId = Value(channelId),
        savedAt = Value(savedAt),
        body = Value(body);
  static Insertable<SavedCopyRow> custom({
    Expression<String>? messageId,
    Expression<String>? channelId,
    Expression<int>? savedAt,
    Expression<String>? body,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (messageId != null) 'message_id': messageId,
      if (channelId != null) 'channel_id': channelId,
      if (savedAt != null) 'saved_at': savedAt,
      if (body != null) 'body': body,
      if (rowid != null) 'rowid': rowid,
    });
  }

  SavedCopiesCompanion copyWith(
      {Value<String>? messageId,
      Value<String>? channelId,
      Value<int>? savedAt,
      Value<String>? body,
      Value<int>? rowid}) {
    return SavedCopiesCompanion(
      messageId: messageId ?? this.messageId,
      channelId: channelId ?? this.channelId,
      savedAt: savedAt ?? this.savedAt,
      body: body ?? this.body,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (messageId.present) {
      map['message_id'] = Variable<String>(messageId.value);
    }
    if (channelId.present) {
      map['channel_id'] = Variable<String>(channelId.value);
    }
    if (savedAt.present) {
      map['saved_at'] = Variable<int>(savedAt.value);
    }
    if (body.present) {
      map['body'] = Variable<String>(body.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('SavedCopiesCompanion(')
          ..write('messageId: $messageId, ')
          ..write('channelId: $channelId, ')
          ..write('savedAt: $savedAt, ')
          ..write('body: $body, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$SlimmDatabase extends GeneratedDatabase {
  _$SlimmDatabase(QueryExecutor e) : super(e);
  $SlimmDatabaseManager get managers => $SlimmDatabaseManager(this);
  late final $ChannelsTable channels = $ChannelsTable(this);
  late final $MessagesTable messages = $MessagesTable(this);
  late final $ChannelCategoriesTable channelCategories =
      $ChannelCategoriesTable(this);
  late final $ChannelDraftsTable channelDrafts = $ChannelDraftsTable(this);
  late final $PendingAttachmentsTable pendingAttachments =
      $PendingAttachmentsTable(this);
  late final $CanvasPersonalLayoutsTable canvasPersonalLayouts =
      $CanvasPersonalLayoutsTable(this);
  late final $StoreOwnersTable storeOwners = $StoreOwnersTable(this);
  late final $SavedCopiesTable savedCopies = $SavedCopiesTable(this);
  late final Index messagesChannelSeq = Index('messages_channel_seq',
      'CREATE INDEX messages_channel_seq ON messages (channel_id, seq DESC)');
  late final Index messagesAuthor = Index('messages_author',
      'CREATE INDEX messages_author ON messages (author_id)');
  late final Index messagesPending = Index('messages_pending',
      'CREATE INDEX messages_pending ON messages (id) WHERE pending = 1');
  late final Index messagesFailed = Index('messages_failed',
      'CREATE INDEX messages_failed ON messages (id) WHERE failed = 1');
  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
        channels,
        messages,
        channelCategories,
        channelDrafts,
        pendingAttachments,
        canvasPersonalLayouts,
        storeOwners,
        savedCopies,
        messagesChannelSeq,
        messagesAuthor,
        messagesPending,
        messagesFailed
      ];
}

typedef $$ChannelsTableCreateCompanionBuilder = ChannelsCompanion Function({
  required String id,
  required String name,
  required String kind,
  required int createdAt,
  Value<String?> topic,
  Value<int> cursor,
  Value<int?> liveSeq,
  Value<int> lastReadSeq,
  Value<int> mentionedSeq,
  Value<bool?> manuallyUnread,
  Value<bool> isPersonalSpace,
  Value<String?> dmParticipantId,
  Value<String?> dmMemberIds,
  Value<int> position,
  Value<int?> opCursor,
  Value<String?> parentMessageId,
  Value<String?> privateUnder,
  Value<String?> categoryId,
  Value<int> slowModeSeconds,
  Value<bool> joinMuted,
  Value<String?> defaultNotification,
  Value<bool?> createsRooms,
  Value<bool?> canvasEnabled,
  Value<bool?> voiceEnabled,
  Value<int?> userLimit,
  Value<String?> roomOwnerId,
  Value<String?> roomLobbyId,
  Value<bool?> roomLocked,
  Value<bool?> restricted,
  Value<DiscordLinkMode?> discordSync,
  Value<int> rowid,
});
typedef $$ChannelsTableUpdateCompanionBuilder = ChannelsCompanion Function({
  Value<String> id,
  Value<String> name,
  Value<String> kind,
  Value<int> createdAt,
  Value<String?> topic,
  Value<int> cursor,
  Value<int?> liveSeq,
  Value<int> lastReadSeq,
  Value<int> mentionedSeq,
  Value<bool?> manuallyUnread,
  Value<bool> isPersonalSpace,
  Value<String?> dmParticipantId,
  Value<String?> dmMemberIds,
  Value<int> position,
  Value<int?> opCursor,
  Value<String?> parentMessageId,
  Value<String?> privateUnder,
  Value<String?> categoryId,
  Value<int> slowModeSeconds,
  Value<bool> joinMuted,
  Value<String?> defaultNotification,
  Value<bool?> createsRooms,
  Value<bool?> canvasEnabled,
  Value<bool?> voiceEnabled,
  Value<int?> userLimit,
  Value<String?> roomOwnerId,
  Value<String?> roomLobbyId,
  Value<bool?> roomLocked,
  Value<bool?> restricted,
  Value<DiscordLinkMode?> discordSync,
  Value<int> rowid,
});

class $$ChannelsTableFilterComposer
    extends Composer<_$SlimmDatabase, $ChannelsTable> {
  $$ChannelsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get name => $composableBuilder(
      column: $table.name, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get kind => $composableBuilder(
      column: $table.kind, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get topic => $composableBuilder(
      column: $table.topic, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get cursor => $composableBuilder(
      column: $table.cursor, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get liveSeq => $composableBuilder(
      column: $table.liveSeq, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get lastReadSeq => $composableBuilder(
      column: $table.lastReadSeq, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get mentionedSeq => $composableBuilder(
      column: $table.mentionedSeq, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get manuallyUnread => $composableBuilder(
      column: $table.manuallyUnread,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get isPersonalSpace => $composableBuilder(
      column: $table.isPersonalSpace,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get dmParticipantId => $composableBuilder(
      column: $table.dmParticipantId,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get dmMemberIds => $composableBuilder(
      column: $table.dmMemberIds, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get position => $composableBuilder(
      column: $table.position, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get opCursor => $composableBuilder(
      column: $table.opCursor, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get parentMessageId => $composableBuilder(
      column: $table.parentMessageId,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get privateUnder => $composableBuilder(
      column: $table.privateUnder, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get categoryId => $composableBuilder(
      column: $table.categoryId, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get slowModeSeconds => $composableBuilder(
      column: $table.slowModeSeconds,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get joinMuted => $composableBuilder(
      column: $table.joinMuted, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get defaultNotification => $composableBuilder(
      column: $table.defaultNotification,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get createsRooms => $composableBuilder(
      column: $table.createsRooms, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get canvasEnabled => $composableBuilder(
      column: $table.canvasEnabled, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get voiceEnabled => $composableBuilder(
      column: $table.voiceEnabled, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get userLimit => $composableBuilder(
      column: $table.userLimit, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get roomOwnerId => $composableBuilder(
      column: $table.roomOwnerId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get roomLobbyId => $composableBuilder(
      column: $table.roomLobbyId, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get roomLocked => $composableBuilder(
      column: $table.roomLocked, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get restricted => $composableBuilder(
      column: $table.restricted, builder: (column) => ColumnFilters(column));

  ColumnWithTypeConverterFilters<DiscordLinkMode?, DiscordLinkMode, String>
      get discordSync => $composableBuilder(
          column: $table.discordSync,
          builder: (column) => ColumnWithTypeConverterFilters(column));
}

class $$ChannelsTableOrderingComposer
    extends Composer<_$SlimmDatabase, $ChannelsTable> {
  $$ChannelsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get name => $composableBuilder(
      column: $table.name, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get kind => $composableBuilder(
      column: $table.kind, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get topic => $composableBuilder(
      column: $table.topic, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get cursor => $composableBuilder(
      column: $table.cursor, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get liveSeq => $composableBuilder(
      column: $table.liveSeq, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get lastReadSeq => $composableBuilder(
      column: $table.lastReadSeq, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get mentionedSeq => $composableBuilder(
      column: $table.mentionedSeq,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get manuallyUnread => $composableBuilder(
      column: $table.manuallyUnread,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get isPersonalSpace => $composableBuilder(
      column: $table.isPersonalSpace,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get dmParticipantId => $composableBuilder(
      column: $table.dmParticipantId,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get dmMemberIds => $composableBuilder(
      column: $table.dmMemberIds, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get position => $composableBuilder(
      column: $table.position, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get opCursor => $composableBuilder(
      column: $table.opCursor, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get parentMessageId => $composableBuilder(
      column: $table.parentMessageId,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get privateUnder => $composableBuilder(
      column: $table.privateUnder,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get categoryId => $composableBuilder(
      column: $table.categoryId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get slowModeSeconds => $composableBuilder(
      column: $table.slowModeSeconds,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get joinMuted => $composableBuilder(
      column: $table.joinMuted, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get defaultNotification => $composableBuilder(
      column: $table.defaultNotification,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get createsRooms => $composableBuilder(
      column: $table.createsRooms,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get canvasEnabled => $composableBuilder(
      column: $table.canvasEnabled,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get voiceEnabled => $composableBuilder(
      column: $table.voiceEnabled,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get userLimit => $composableBuilder(
      column: $table.userLimit, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get roomOwnerId => $composableBuilder(
      column: $table.roomOwnerId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get roomLobbyId => $composableBuilder(
      column: $table.roomLobbyId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get roomLocked => $composableBuilder(
      column: $table.roomLocked, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get restricted => $composableBuilder(
      column: $table.restricted, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get discordSync => $composableBuilder(
      column: $table.discordSync, builder: (column) => ColumnOrderings(column));
}

class $$ChannelsTableAnnotationComposer
    extends Composer<_$SlimmDatabase, $ChannelsTable> {
  $$ChannelsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<String> get kind =>
      $composableBuilder(column: $table.kind, builder: (column) => column);

  GeneratedColumn<int> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<String> get topic =>
      $composableBuilder(column: $table.topic, builder: (column) => column);

  GeneratedColumn<int> get cursor =>
      $composableBuilder(column: $table.cursor, builder: (column) => column);

  GeneratedColumn<int> get liveSeq =>
      $composableBuilder(column: $table.liveSeq, builder: (column) => column);

  GeneratedColumn<int> get lastReadSeq => $composableBuilder(
      column: $table.lastReadSeq, builder: (column) => column);

  GeneratedColumn<int> get mentionedSeq => $composableBuilder(
      column: $table.mentionedSeq, builder: (column) => column);

  GeneratedColumn<bool> get manuallyUnread => $composableBuilder(
      column: $table.manuallyUnread, builder: (column) => column);

  GeneratedColumn<bool> get isPersonalSpace => $composableBuilder(
      column: $table.isPersonalSpace, builder: (column) => column);

  GeneratedColumn<String> get dmParticipantId => $composableBuilder(
      column: $table.dmParticipantId, builder: (column) => column);

  GeneratedColumn<String> get dmMemberIds => $composableBuilder(
      column: $table.dmMemberIds, builder: (column) => column);

  GeneratedColumn<int> get position =>
      $composableBuilder(column: $table.position, builder: (column) => column);

  GeneratedColumn<int> get opCursor =>
      $composableBuilder(column: $table.opCursor, builder: (column) => column);

  GeneratedColumn<String> get parentMessageId => $composableBuilder(
      column: $table.parentMessageId, builder: (column) => column);

  GeneratedColumn<String> get privateUnder => $composableBuilder(
      column: $table.privateUnder, builder: (column) => column);

  GeneratedColumn<String> get categoryId => $composableBuilder(
      column: $table.categoryId, builder: (column) => column);

  GeneratedColumn<int> get slowModeSeconds => $composableBuilder(
      column: $table.slowModeSeconds, builder: (column) => column);

  GeneratedColumn<bool> get joinMuted =>
      $composableBuilder(column: $table.joinMuted, builder: (column) => column);

  GeneratedColumn<String> get defaultNotification => $composableBuilder(
      column: $table.defaultNotification, builder: (column) => column);

  GeneratedColumn<bool> get createsRooms => $composableBuilder(
      column: $table.createsRooms, builder: (column) => column);

  GeneratedColumn<bool> get canvasEnabled => $composableBuilder(
      column: $table.canvasEnabled, builder: (column) => column);

  GeneratedColumn<bool> get voiceEnabled => $composableBuilder(
      column: $table.voiceEnabled, builder: (column) => column);

  GeneratedColumn<int> get userLimit =>
      $composableBuilder(column: $table.userLimit, builder: (column) => column);

  GeneratedColumn<String> get roomOwnerId => $composableBuilder(
      column: $table.roomOwnerId, builder: (column) => column);

  GeneratedColumn<String> get roomLobbyId => $composableBuilder(
      column: $table.roomLobbyId, builder: (column) => column);

  GeneratedColumn<bool> get roomLocked => $composableBuilder(
      column: $table.roomLocked, builder: (column) => column);

  GeneratedColumn<bool> get restricted => $composableBuilder(
      column: $table.restricted, builder: (column) => column);

  GeneratedColumnWithTypeConverter<DiscordLinkMode?, String> get discordSync =>
      $composableBuilder(
          column: $table.discordSync, builder: (column) => column);
}

class $$ChannelsTableTableManager extends RootTableManager<
    _$SlimmDatabase,
    $ChannelsTable,
    Channel,
    $$ChannelsTableFilterComposer,
    $$ChannelsTableOrderingComposer,
    $$ChannelsTableAnnotationComposer,
    $$ChannelsTableCreateCompanionBuilder,
    $$ChannelsTableUpdateCompanionBuilder,
    (Channel, BaseReferences<_$SlimmDatabase, $ChannelsTable, Channel>),
    Channel,
    PrefetchHooks Function()> {
  $$ChannelsTableTableManager(_$SlimmDatabase db, $ChannelsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ChannelsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ChannelsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ChannelsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> id = const Value.absent(),
            Value<String> name = const Value.absent(),
            Value<String> kind = const Value.absent(),
            Value<int> createdAt = const Value.absent(),
            Value<String?> topic = const Value.absent(),
            Value<int> cursor = const Value.absent(),
            Value<int?> liveSeq = const Value.absent(),
            Value<int> lastReadSeq = const Value.absent(),
            Value<int> mentionedSeq = const Value.absent(),
            Value<bool?> manuallyUnread = const Value.absent(),
            Value<bool> isPersonalSpace = const Value.absent(),
            Value<String?> dmParticipantId = const Value.absent(),
            Value<String?> dmMemberIds = const Value.absent(),
            Value<int> position = const Value.absent(),
            Value<int?> opCursor = const Value.absent(),
            Value<String?> parentMessageId = const Value.absent(),
            Value<String?> privateUnder = const Value.absent(),
            Value<String?> categoryId = const Value.absent(),
            Value<int> slowModeSeconds = const Value.absent(),
            Value<bool> joinMuted = const Value.absent(),
            Value<String?> defaultNotification = const Value.absent(),
            Value<bool?> createsRooms = const Value.absent(),
            Value<bool?> canvasEnabled = const Value.absent(),
            Value<bool?> voiceEnabled = const Value.absent(),
            Value<int?> userLimit = const Value.absent(),
            Value<String?> roomOwnerId = const Value.absent(),
            Value<String?> roomLobbyId = const Value.absent(),
            Value<bool?> roomLocked = const Value.absent(),
            Value<bool?> restricted = const Value.absent(),
            Value<DiscordLinkMode?> discordSync = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              ChannelsCompanion(
            id: id,
            name: name,
            kind: kind,
            createdAt: createdAt,
            topic: topic,
            cursor: cursor,
            liveSeq: liveSeq,
            lastReadSeq: lastReadSeq,
            mentionedSeq: mentionedSeq,
            manuallyUnread: manuallyUnread,
            isPersonalSpace: isPersonalSpace,
            dmParticipantId: dmParticipantId,
            dmMemberIds: dmMemberIds,
            position: position,
            opCursor: opCursor,
            parentMessageId: parentMessageId,
            privateUnder: privateUnder,
            categoryId: categoryId,
            slowModeSeconds: slowModeSeconds,
            joinMuted: joinMuted,
            defaultNotification: defaultNotification,
            createsRooms: createsRooms,
            canvasEnabled: canvasEnabled,
            voiceEnabled: voiceEnabled,
            userLimit: userLimit,
            roomOwnerId: roomOwnerId,
            roomLobbyId: roomLobbyId,
            roomLocked: roomLocked,
            restricted: restricted,
            discordSync: discordSync,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String id,
            required String name,
            required String kind,
            required int createdAt,
            Value<String?> topic = const Value.absent(),
            Value<int> cursor = const Value.absent(),
            Value<int?> liveSeq = const Value.absent(),
            Value<int> lastReadSeq = const Value.absent(),
            Value<int> mentionedSeq = const Value.absent(),
            Value<bool?> manuallyUnread = const Value.absent(),
            Value<bool> isPersonalSpace = const Value.absent(),
            Value<String?> dmParticipantId = const Value.absent(),
            Value<String?> dmMemberIds = const Value.absent(),
            Value<int> position = const Value.absent(),
            Value<int?> opCursor = const Value.absent(),
            Value<String?> parentMessageId = const Value.absent(),
            Value<String?> privateUnder = const Value.absent(),
            Value<String?> categoryId = const Value.absent(),
            Value<int> slowModeSeconds = const Value.absent(),
            Value<bool> joinMuted = const Value.absent(),
            Value<String?> defaultNotification = const Value.absent(),
            Value<bool?> createsRooms = const Value.absent(),
            Value<bool?> canvasEnabled = const Value.absent(),
            Value<bool?> voiceEnabled = const Value.absent(),
            Value<int?> userLimit = const Value.absent(),
            Value<String?> roomOwnerId = const Value.absent(),
            Value<String?> roomLobbyId = const Value.absent(),
            Value<bool?> roomLocked = const Value.absent(),
            Value<bool?> restricted = const Value.absent(),
            Value<DiscordLinkMode?> discordSync = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              ChannelsCompanion.insert(
            id: id,
            name: name,
            kind: kind,
            createdAt: createdAt,
            topic: topic,
            cursor: cursor,
            liveSeq: liveSeq,
            lastReadSeq: lastReadSeq,
            mentionedSeq: mentionedSeq,
            manuallyUnread: manuallyUnread,
            isPersonalSpace: isPersonalSpace,
            dmParticipantId: dmParticipantId,
            dmMemberIds: dmMemberIds,
            position: position,
            opCursor: opCursor,
            parentMessageId: parentMessageId,
            privateUnder: privateUnder,
            categoryId: categoryId,
            slowModeSeconds: slowModeSeconds,
            joinMuted: joinMuted,
            defaultNotification: defaultNotification,
            createsRooms: createsRooms,
            canvasEnabled: canvasEnabled,
            voiceEnabled: voiceEnabled,
            userLimit: userLimit,
            roomOwnerId: roomOwnerId,
            roomLobbyId: roomLobbyId,
            roomLocked: roomLocked,
            restricted: restricted,
            discordSync: discordSync,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (
                    e.readTable<$ChannelsTable, Channel>(table),
                    BaseReferences<_$SlimmDatabase, $ChannelsTable, Channel>(
                        db, table, e)
                  ))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$ChannelsTableProcessedTableManager = ProcessedTableManager<
    _$SlimmDatabase,
    $ChannelsTable,
    Channel,
    $$ChannelsTableFilterComposer,
    $$ChannelsTableOrderingComposer,
    $$ChannelsTableAnnotationComposer,
    $$ChannelsTableCreateCompanionBuilder,
    $$ChannelsTableUpdateCompanionBuilder,
    (Channel, BaseReferences<_$SlimmDatabase, $ChannelsTable, Channel>),
    Channel,
    PrefetchHooks Function()>;
typedef $$MessagesTableCreateCompanionBuilder = MessagesCompanion Function({
  required String id,
  required String channelId,
  Value<String?> authorId,
  Value<String?> authorDisplayName,
  Value<int> seq,
  required String content,
  required int createdAt,
  Value<int?> editedAt,
  Value<String?> replyToId,
  Value<String?> forwardedMessageId,
  Value<String?> forwardedChannelId,
  Value<String?> forwardedAuthorId,
  Value<String?> forwardedAuthorDisplayName,
  Value<int?> forwardedAuthorAvatarUpdatedAt,
  Value<int?> forwardedCreatedAt,
  Value<String?> forwardedContent,
  Value<bool> forwardedRemoved,
  Value<bool> linkPreviewsRemoved,
  Value<bool> mentionsMe,
  Value<bool> mentionUnsure,
  Value<bool> pending,
  Value<bool> failed,
  Value<String?> failureReason,
  Value<String?> gist,
  Value<String?> copiedMentions,
  Value<String?> forwardedMentions,
  Value<bool> onDiscord,
  Value<DiscordReply?> sentToDiscord,
  Value<int> rowid,
});
typedef $$MessagesTableUpdateCompanionBuilder = MessagesCompanion Function({
  Value<String> id,
  Value<String> channelId,
  Value<String?> authorId,
  Value<String?> authorDisplayName,
  Value<int> seq,
  Value<String> content,
  Value<int> createdAt,
  Value<int?> editedAt,
  Value<String?> replyToId,
  Value<String?> forwardedMessageId,
  Value<String?> forwardedChannelId,
  Value<String?> forwardedAuthorId,
  Value<String?> forwardedAuthorDisplayName,
  Value<int?> forwardedAuthorAvatarUpdatedAt,
  Value<int?> forwardedCreatedAt,
  Value<String?> forwardedContent,
  Value<bool> forwardedRemoved,
  Value<bool> linkPreviewsRemoved,
  Value<bool> mentionsMe,
  Value<bool> mentionUnsure,
  Value<bool> pending,
  Value<bool> failed,
  Value<String?> failureReason,
  Value<String?> gist,
  Value<String?> copiedMentions,
  Value<String?> forwardedMentions,
  Value<bool> onDiscord,
  Value<DiscordReply?> sentToDiscord,
  Value<int> rowid,
});

class $$MessagesTableFilterComposer
    extends Composer<_$SlimmDatabase, $MessagesTable> {
  $$MessagesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get channelId => $composableBuilder(
      column: $table.channelId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get authorId => $composableBuilder(
      column: $table.authorId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get authorDisplayName => $composableBuilder(
      column: $table.authorDisplayName,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get seq => $composableBuilder(
      column: $table.seq, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get content => $composableBuilder(
      column: $table.content, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get editedAt => $composableBuilder(
      column: $table.editedAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get replyToId => $composableBuilder(
      column: $table.replyToId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get forwardedMessageId => $composableBuilder(
      column: $table.forwardedMessageId,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get forwardedChannelId => $composableBuilder(
      column: $table.forwardedChannelId,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get forwardedAuthorId => $composableBuilder(
      column: $table.forwardedAuthorId,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get forwardedAuthorDisplayName => $composableBuilder(
      column: $table.forwardedAuthorDisplayName,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get forwardedAuthorAvatarUpdatedAt => $composableBuilder(
      column: $table.forwardedAuthorAvatarUpdatedAt,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get forwardedCreatedAt => $composableBuilder(
      column: $table.forwardedCreatedAt,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get forwardedContent => $composableBuilder(
      column: $table.forwardedContent,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get forwardedRemoved => $composableBuilder(
      column: $table.forwardedRemoved,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get linkPreviewsRemoved => $composableBuilder(
      column: $table.linkPreviewsRemoved,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get mentionsMe => $composableBuilder(
      column: $table.mentionsMe, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get mentionUnsure => $composableBuilder(
      column: $table.mentionUnsure, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get pending => $composableBuilder(
      column: $table.pending, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get failed => $composableBuilder(
      column: $table.failed, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get failureReason => $composableBuilder(
      column: $table.failureReason, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get gist => $composableBuilder(
      column: $table.gist, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get copiedMentions => $composableBuilder(
      column: $table.copiedMentions,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get forwardedMentions => $composableBuilder(
      column: $table.forwardedMentions,
      builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get onDiscord => $composableBuilder(
      column: $table.onDiscord, builder: (column) => ColumnFilters(column));

  ColumnWithTypeConverterFilters<DiscordReply?, DiscordReply, String>
      get sentToDiscord => $composableBuilder(
          column: $table.sentToDiscord,
          builder: (column) => ColumnWithTypeConverterFilters(column));
}

class $$MessagesTableOrderingComposer
    extends Composer<_$SlimmDatabase, $MessagesTable> {
  $$MessagesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get channelId => $composableBuilder(
      column: $table.channelId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get authorId => $composableBuilder(
      column: $table.authorId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get authorDisplayName => $composableBuilder(
      column: $table.authorDisplayName,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get seq => $composableBuilder(
      column: $table.seq, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get content => $composableBuilder(
      column: $table.content, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get createdAt => $composableBuilder(
      column: $table.createdAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get editedAt => $composableBuilder(
      column: $table.editedAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get replyToId => $composableBuilder(
      column: $table.replyToId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get forwardedMessageId => $composableBuilder(
      column: $table.forwardedMessageId,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get forwardedChannelId => $composableBuilder(
      column: $table.forwardedChannelId,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get forwardedAuthorId => $composableBuilder(
      column: $table.forwardedAuthorId,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get forwardedAuthorDisplayName => $composableBuilder(
      column: $table.forwardedAuthorDisplayName,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get forwardedAuthorAvatarUpdatedAt => $composableBuilder(
      column: $table.forwardedAuthorAvatarUpdatedAt,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get forwardedCreatedAt => $composableBuilder(
      column: $table.forwardedCreatedAt,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get forwardedContent => $composableBuilder(
      column: $table.forwardedContent,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get forwardedRemoved => $composableBuilder(
      column: $table.forwardedRemoved,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get linkPreviewsRemoved => $composableBuilder(
      column: $table.linkPreviewsRemoved,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get mentionsMe => $composableBuilder(
      column: $table.mentionsMe, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get mentionUnsure => $composableBuilder(
      column: $table.mentionUnsure,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get pending => $composableBuilder(
      column: $table.pending, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get failed => $composableBuilder(
      column: $table.failed, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get failureReason => $composableBuilder(
      column: $table.failureReason,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get gist => $composableBuilder(
      column: $table.gist, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get copiedMentions => $composableBuilder(
      column: $table.copiedMentions,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get forwardedMentions => $composableBuilder(
      column: $table.forwardedMentions,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get onDiscord => $composableBuilder(
      column: $table.onDiscord, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get sentToDiscord => $composableBuilder(
      column: $table.sentToDiscord,
      builder: (column) => ColumnOrderings(column));
}

class $$MessagesTableAnnotationComposer
    extends Composer<_$SlimmDatabase, $MessagesTable> {
  $$MessagesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get channelId =>
      $composableBuilder(column: $table.channelId, builder: (column) => column);

  GeneratedColumn<String> get authorId =>
      $composableBuilder(column: $table.authorId, builder: (column) => column);

  GeneratedColumn<String> get authorDisplayName => $composableBuilder(
      column: $table.authorDisplayName, builder: (column) => column);

  GeneratedColumn<int> get seq =>
      $composableBuilder(column: $table.seq, builder: (column) => column);

  GeneratedColumn<String> get content =>
      $composableBuilder(column: $table.content, builder: (column) => column);

  GeneratedColumn<int> get createdAt =>
      $composableBuilder(column: $table.createdAt, builder: (column) => column);

  GeneratedColumn<int> get editedAt =>
      $composableBuilder(column: $table.editedAt, builder: (column) => column);

  GeneratedColumn<String> get replyToId =>
      $composableBuilder(column: $table.replyToId, builder: (column) => column);

  GeneratedColumn<String> get forwardedMessageId => $composableBuilder(
      column: $table.forwardedMessageId, builder: (column) => column);

  GeneratedColumn<String> get forwardedChannelId => $composableBuilder(
      column: $table.forwardedChannelId, builder: (column) => column);

  GeneratedColumn<String> get forwardedAuthorId => $composableBuilder(
      column: $table.forwardedAuthorId, builder: (column) => column);

  GeneratedColumn<String> get forwardedAuthorDisplayName => $composableBuilder(
      column: $table.forwardedAuthorDisplayName, builder: (column) => column);

  GeneratedColumn<int> get forwardedAuthorAvatarUpdatedAt => $composableBuilder(
      column: $table.forwardedAuthorAvatarUpdatedAt,
      builder: (column) => column);

  GeneratedColumn<int> get forwardedCreatedAt => $composableBuilder(
      column: $table.forwardedCreatedAt, builder: (column) => column);

  GeneratedColumn<String> get forwardedContent => $composableBuilder(
      column: $table.forwardedContent, builder: (column) => column);

  GeneratedColumn<bool> get forwardedRemoved => $composableBuilder(
      column: $table.forwardedRemoved, builder: (column) => column);

  GeneratedColumn<bool> get linkPreviewsRemoved => $composableBuilder(
      column: $table.linkPreviewsRemoved, builder: (column) => column);

  GeneratedColumn<bool> get mentionsMe => $composableBuilder(
      column: $table.mentionsMe, builder: (column) => column);

  GeneratedColumn<bool> get mentionUnsure => $composableBuilder(
      column: $table.mentionUnsure, builder: (column) => column);

  GeneratedColumn<bool> get pending =>
      $composableBuilder(column: $table.pending, builder: (column) => column);

  GeneratedColumn<bool> get failed =>
      $composableBuilder(column: $table.failed, builder: (column) => column);

  GeneratedColumn<String> get failureReason => $composableBuilder(
      column: $table.failureReason, builder: (column) => column);

  GeneratedColumn<String> get gist =>
      $composableBuilder(column: $table.gist, builder: (column) => column);

  GeneratedColumn<String> get copiedMentions => $composableBuilder(
      column: $table.copiedMentions, builder: (column) => column);

  GeneratedColumn<String> get forwardedMentions => $composableBuilder(
      column: $table.forwardedMentions, builder: (column) => column);

  GeneratedColumn<bool> get onDiscord =>
      $composableBuilder(column: $table.onDiscord, builder: (column) => column);

  GeneratedColumnWithTypeConverter<DiscordReply?, String> get sentToDiscord =>
      $composableBuilder(
          column: $table.sentToDiscord, builder: (column) => column);
}

class $$MessagesTableTableManager extends RootTableManager<
    _$SlimmDatabase,
    $MessagesTable,
    MessageRow,
    $$MessagesTableFilterComposer,
    $$MessagesTableOrderingComposer,
    $$MessagesTableAnnotationComposer,
    $$MessagesTableCreateCompanionBuilder,
    $$MessagesTableUpdateCompanionBuilder,
    (MessageRow, BaseReferences<_$SlimmDatabase, $MessagesTable, MessageRow>),
    MessageRow,
    PrefetchHooks Function()> {
  $$MessagesTableTableManager(_$SlimmDatabase db, $MessagesTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$MessagesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$MessagesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$MessagesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> id = const Value.absent(),
            Value<String> channelId = const Value.absent(),
            Value<String?> authorId = const Value.absent(),
            Value<String?> authorDisplayName = const Value.absent(),
            Value<int> seq = const Value.absent(),
            Value<String> content = const Value.absent(),
            Value<int> createdAt = const Value.absent(),
            Value<int?> editedAt = const Value.absent(),
            Value<String?> replyToId = const Value.absent(),
            Value<String?> forwardedMessageId = const Value.absent(),
            Value<String?> forwardedChannelId = const Value.absent(),
            Value<String?> forwardedAuthorId = const Value.absent(),
            Value<String?> forwardedAuthorDisplayName = const Value.absent(),
            Value<int?> forwardedAuthorAvatarUpdatedAt = const Value.absent(),
            Value<int?> forwardedCreatedAt = const Value.absent(),
            Value<String?> forwardedContent = const Value.absent(),
            Value<bool> forwardedRemoved = const Value.absent(),
            Value<bool> linkPreviewsRemoved = const Value.absent(),
            Value<bool> mentionsMe = const Value.absent(),
            Value<bool> mentionUnsure = const Value.absent(),
            Value<bool> pending = const Value.absent(),
            Value<bool> failed = const Value.absent(),
            Value<String?> failureReason = const Value.absent(),
            Value<String?> gist = const Value.absent(),
            Value<String?> copiedMentions = const Value.absent(),
            Value<String?> forwardedMentions = const Value.absent(),
            Value<bool> onDiscord = const Value.absent(),
            Value<DiscordReply?> sentToDiscord = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              MessagesCompanion(
            id: id,
            channelId: channelId,
            authorId: authorId,
            authorDisplayName: authorDisplayName,
            seq: seq,
            content: content,
            createdAt: createdAt,
            editedAt: editedAt,
            replyToId: replyToId,
            forwardedMessageId: forwardedMessageId,
            forwardedChannelId: forwardedChannelId,
            forwardedAuthorId: forwardedAuthorId,
            forwardedAuthorDisplayName: forwardedAuthorDisplayName,
            forwardedAuthorAvatarUpdatedAt: forwardedAuthorAvatarUpdatedAt,
            forwardedCreatedAt: forwardedCreatedAt,
            forwardedContent: forwardedContent,
            forwardedRemoved: forwardedRemoved,
            linkPreviewsRemoved: linkPreviewsRemoved,
            mentionsMe: mentionsMe,
            mentionUnsure: mentionUnsure,
            pending: pending,
            failed: failed,
            failureReason: failureReason,
            gist: gist,
            copiedMentions: copiedMentions,
            forwardedMentions: forwardedMentions,
            onDiscord: onDiscord,
            sentToDiscord: sentToDiscord,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String id,
            required String channelId,
            Value<String?> authorId = const Value.absent(),
            Value<String?> authorDisplayName = const Value.absent(),
            Value<int> seq = const Value.absent(),
            required String content,
            required int createdAt,
            Value<int?> editedAt = const Value.absent(),
            Value<String?> replyToId = const Value.absent(),
            Value<String?> forwardedMessageId = const Value.absent(),
            Value<String?> forwardedChannelId = const Value.absent(),
            Value<String?> forwardedAuthorId = const Value.absent(),
            Value<String?> forwardedAuthorDisplayName = const Value.absent(),
            Value<int?> forwardedAuthorAvatarUpdatedAt = const Value.absent(),
            Value<int?> forwardedCreatedAt = const Value.absent(),
            Value<String?> forwardedContent = const Value.absent(),
            Value<bool> forwardedRemoved = const Value.absent(),
            Value<bool> linkPreviewsRemoved = const Value.absent(),
            Value<bool> mentionsMe = const Value.absent(),
            Value<bool> mentionUnsure = const Value.absent(),
            Value<bool> pending = const Value.absent(),
            Value<bool> failed = const Value.absent(),
            Value<String?> failureReason = const Value.absent(),
            Value<String?> gist = const Value.absent(),
            Value<String?> copiedMentions = const Value.absent(),
            Value<String?> forwardedMentions = const Value.absent(),
            Value<bool> onDiscord = const Value.absent(),
            Value<DiscordReply?> sentToDiscord = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              MessagesCompanion.insert(
            id: id,
            channelId: channelId,
            authorId: authorId,
            authorDisplayName: authorDisplayName,
            seq: seq,
            content: content,
            createdAt: createdAt,
            editedAt: editedAt,
            replyToId: replyToId,
            forwardedMessageId: forwardedMessageId,
            forwardedChannelId: forwardedChannelId,
            forwardedAuthorId: forwardedAuthorId,
            forwardedAuthorDisplayName: forwardedAuthorDisplayName,
            forwardedAuthorAvatarUpdatedAt: forwardedAuthorAvatarUpdatedAt,
            forwardedCreatedAt: forwardedCreatedAt,
            forwardedContent: forwardedContent,
            forwardedRemoved: forwardedRemoved,
            linkPreviewsRemoved: linkPreviewsRemoved,
            mentionsMe: mentionsMe,
            mentionUnsure: mentionUnsure,
            pending: pending,
            failed: failed,
            failureReason: failureReason,
            gist: gist,
            copiedMentions: copiedMentions,
            forwardedMentions: forwardedMentions,
            onDiscord: onDiscord,
            sentToDiscord: sentToDiscord,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (
                    e.readTable<$MessagesTable, MessageRow>(table),
                    BaseReferences<_$SlimmDatabase, $MessagesTable, MessageRow>(
                        db, table, e)
                  ))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$MessagesTableProcessedTableManager = ProcessedTableManager<
    _$SlimmDatabase,
    $MessagesTable,
    MessageRow,
    $$MessagesTableFilterComposer,
    $$MessagesTableOrderingComposer,
    $$MessagesTableAnnotationComposer,
    $$MessagesTableCreateCompanionBuilder,
    $$MessagesTableUpdateCompanionBuilder,
    (MessageRow, BaseReferences<_$SlimmDatabase, $MessagesTable, MessageRow>),
    MessageRow,
    PrefetchHooks Function()>;
typedef $$ChannelCategoriesTableCreateCompanionBuilder
    = ChannelCategoriesCompanion Function({
  required String id,
  required String name,
  Value<int> position,
  Value<String?> parentId,
  Value<bool?> manageable,
  Value<bool?> fileable,
  Value<int> rowid,
});
typedef $$ChannelCategoriesTableUpdateCompanionBuilder
    = ChannelCategoriesCompanion Function({
  Value<String> id,
  Value<String> name,
  Value<int> position,
  Value<String?> parentId,
  Value<bool?> manageable,
  Value<bool?> fileable,
  Value<int> rowid,
});

class $$ChannelCategoriesTableFilterComposer
    extends Composer<_$SlimmDatabase, $ChannelCategoriesTable> {
  $$ChannelCategoriesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get name => $composableBuilder(
      column: $table.name, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get position => $composableBuilder(
      column: $table.position, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get parentId => $composableBuilder(
      column: $table.parentId, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get manageable => $composableBuilder(
      column: $table.manageable, builder: (column) => ColumnFilters(column));

  ColumnFilters<bool> get fileable => $composableBuilder(
      column: $table.fileable, builder: (column) => ColumnFilters(column));
}

class $$ChannelCategoriesTableOrderingComposer
    extends Composer<_$SlimmDatabase, $ChannelCategoriesTable> {
  $$ChannelCategoriesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get id => $composableBuilder(
      column: $table.id, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get name => $composableBuilder(
      column: $table.name, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get position => $composableBuilder(
      column: $table.position, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get parentId => $composableBuilder(
      column: $table.parentId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get manageable => $composableBuilder(
      column: $table.manageable, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get fileable => $composableBuilder(
      column: $table.fileable, builder: (column) => ColumnOrderings(column));
}

class $$ChannelCategoriesTableAnnotationComposer
    extends Composer<_$SlimmDatabase, $ChannelCategoriesTable> {
  $$ChannelCategoriesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get id =>
      $composableBuilder(column: $table.id, builder: (column) => column);

  GeneratedColumn<String> get name =>
      $composableBuilder(column: $table.name, builder: (column) => column);

  GeneratedColumn<int> get position =>
      $composableBuilder(column: $table.position, builder: (column) => column);

  GeneratedColumn<String> get parentId =>
      $composableBuilder(column: $table.parentId, builder: (column) => column);

  GeneratedColumn<bool> get manageable => $composableBuilder(
      column: $table.manageable, builder: (column) => column);

  GeneratedColumn<bool> get fileable =>
      $composableBuilder(column: $table.fileable, builder: (column) => column);
}

class $$ChannelCategoriesTableTableManager extends RootTableManager<
    _$SlimmDatabase,
    $ChannelCategoriesTable,
    ChannelCategoryRow,
    $$ChannelCategoriesTableFilterComposer,
    $$ChannelCategoriesTableOrderingComposer,
    $$ChannelCategoriesTableAnnotationComposer,
    $$ChannelCategoriesTableCreateCompanionBuilder,
    $$ChannelCategoriesTableUpdateCompanionBuilder,
    (
      ChannelCategoryRow,
      BaseReferences<_$SlimmDatabase, $ChannelCategoriesTable,
          ChannelCategoryRow>
    ),
    ChannelCategoryRow,
    PrefetchHooks Function()> {
  $$ChannelCategoriesTableTableManager(
      _$SlimmDatabase db, $ChannelCategoriesTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ChannelCategoriesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ChannelCategoriesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ChannelCategoriesTableAnnotationComposer(
                  $db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> id = const Value.absent(),
            Value<String> name = const Value.absent(),
            Value<int> position = const Value.absent(),
            Value<String?> parentId = const Value.absent(),
            Value<bool?> manageable = const Value.absent(),
            Value<bool?> fileable = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              ChannelCategoriesCompanion(
            id: id,
            name: name,
            position: position,
            parentId: parentId,
            manageable: manageable,
            fileable: fileable,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String id,
            required String name,
            Value<int> position = const Value.absent(),
            Value<String?> parentId = const Value.absent(),
            Value<bool?> manageable = const Value.absent(),
            Value<bool?> fileable = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              ChannelCategoriesCompanion.insert(
            id: id,
            name: name,
            position: position,
            parentId: parentId,
            manageable: manageable,
            fileable: fileable,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (
                    e.readTable<$ChannelCategoriesTable, ChannelCategoryRow>(
                        table),
                    BaseReferences<_$SlimmDatabase, $ChannelCategoriesTable,
                        ChannelCategoryRow>(db, table, e)
                  ))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$ChannelCategoriesTableProcessedTableManager = ProcessedTableManager<
    _$SlimmDatabase,
    $ChannelCategoriesTable,
    ChannelCategoryRow,
    $$ChannelCategoriesTableFilterComposer,
    $$ChannelCategoriesTableOrderingComposer,
    $$ChannelCategoriesTableAnnotationComposer,
    $$ChannelCategoriesTableCreateCompanionBuilder,
    $$ChannelCategoriesTableUpdateCompanionBuilder,
    (
      ChannelCategoryRow,
      BaseReferences<_$SlimmDatabase, $ChannelCategoriesTable,
          ChannelCategoryRow>
    ),
    ChannelCategoryRow,
    PrefetchHooks Function()>;
typedef $$ChannelDraftsTableCreateCompanionBuilder = ChannelDraftsCompanion
    Function({
  required String channelId,
  required String body,
  required int updatedAt,
  Value<int> rowid,
});
typedef $$ChannelDraftsTableUpdateCompanionBuilder = ChannelDraftsCompanion
    Function({
  Value<String> channelId,
  Value<String> body,
  Value<int> updatedAt,
  Value<int> rowid,
});

class $$ChannelDraftsTableFilterComposer
    extends Composer<_$SlimmDatabase, $ChannelDraftsTable> {
  $$ChannelDraftsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get channelId => $composableBuilder(
      column: $table.channelId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get body => $composableBuilder(
      column: $table.body, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnFilters(column));
}

class $$ChannelDraftsTableOrderingComposer
    extends Composer<_$SlimmDatabase, $ChannelDraftsTable> {
  $$ChannelDraftsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get channelId => $composableBuilder(
      column: $table.channelId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get body => $composableBuilder(
      column: $table.body, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnOrderings(column));
}

class $$ChannelDraftsTableAnnotationComposer
    extends Composer<_$SlimmDatabase, $ChannelDraftsTable> {
  $$ChannelDraftsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get channelId =>
      $composableBuilder(column: $table.channelId, builder: (column) => column);

  GeneratedColumn<String> get body =>
      $composableBuilder(column: $table.body, builder: (column) => column);

  GeneratedColumn<int> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$ChannelDraftsTableTableManager extends RootTableManager<
    _$SlimmDatabase,
    $ChannelDraftsTable,
    ChannelDraftRow,
    $$ChannelDraftsTableFilterComposer,
    $$ChannelDraftsTableOrderingComposer,
    $$ChannelDraftsTableAnnotationComposer,
    $$ChannelDraftsTableCreateCompanionBuilder,
    $$ChannelDraftsTableUpdateCompanionBuilder,
    (
      ChannelDraftRow,
      BaseReferences<_$SlimmDatabase, $ChannelDraftsTable, ChannelDraftRow>
    ),
    ChannelDraftRow,
    PrefetchHooks Function()> {
  $$ChannelDraftsTableTableManager(
      _$SlimmDatabase db, $ChannelDraftsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$ChannelDraftsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$ChannelDraftsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$ChannelDraftsTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> channelId = const Value.absent(),
            Value<String> body = const Value.absent(),
            Value<int> updatedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              ChannelDraftsCompanion(
            channelId: channelId,
            body: body,
            updatedAt: updatedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String channelId,
            required String body,
            required int updatedAt,
            Value<int> rowid = const Value.absent(),
          }) =>
              ChannelDraftsCompanion.insert(
            channelId: channelId,
            body: body,
            updatedAt: updatedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (
                    e.readTable<$ChannelDraftsTable, ChannelDraftRow>(table),
                    BaseReferences<_$SlimmDatabase, $ChannelDraftsTable,
                        ChannelDraftRow>(db, table, e)
                  ))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$ChannelDraftsTableProcessedTableManager = ProcessedTableManager<
    _$SlimmDatabase,
    $ChannelDraftsTable,
    ChannelDraftRow,
    $$ChannelDraftsTableFilterComposer,
    $$ChannelDraftsTableOrderingComposer,
    $$ChannelDraftsTableAnnotationComposer,
    $$ChannelDraftsTableCreateCompanionBuilder,
    $$ChannelDraftsTableUpdateCompanionBuilder,
    (
      ChannelDraftRow,
      BaseReferences<_$SlimmDatabase, $ChannelDraftsTable, ChannelDraftRow>
    ),
    ChannelDraftRow,
    PrefetchHooks Function()>;
typedef $$PendingAttachmentsTableCreateCompanionBuilder
    = PendingAttachmentsCompanion Function({
  required String messageId,
  required List<String> attachmentIds,
  Value<bool?> mentionReply,
  Value<String?> attachmentInfo,
  Value<int> rowid,
});
typedef $$PendingAttachmentsTableUpdateCompanionBuilder
    = PendingAttachmentsCompanion Function({
  Value<String> messageId,
  Value<List<String>> attachmentIds,
  Value<bool?> mentionReply,
  Value<String?> attachmentInfo,
  Value<int> rowid,
});

class $$PendingAttachmentsTableFilterComposer
    extends Composer<_$SlimmDatabase, $PendingAttachmentsTable> {
  $$PendingAttachmentsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get messageId => $composableBuilder(
      column: $table.messageId, builder: (column) => ColumnFilters(column));

  ColumnWithTypeConverterFilters<List<String>, List<String>, String>
      get attachmentIds => $composableBuilder(
          column: $table.attachmentIds,
          builder: (column) => ColumnWithTypeConverterFilters(column));

  ColumnFilters<bool> get mentionReply => $composableBuilder(
      column: $table.mentionReply, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get attachmentInfo => $composableBuilder(
      column: $table.attachmentInfo,
      builder: (column) => ColumnFilters(column));
}

class $$PendingAttachmentsTableOrderingComposer
    extends Composer<_$SlimmDatabase, $PendingAttachmentsTable> {
  $$PendingAttachmentsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get messageId => $composableBuilder(
      column: $table.messageId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get attachmentIds => $composableBuilder(
      column: $table.attachmentIds,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<bool> get mentionReply => $composableBuilder(
      column: $table.mentionReply,
      builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get attachmentInfo => $composableBuilder(
      column: $table.attachmentInfo,
      builder: (column) => ColumnOrderings(column));
}

class $$PendingAttachmentsTableAnnotationComposer
    extends Composer<_$SlimmDatabase, $PendingAttachmentsTable> {
  $$PendingAttachmentsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get messageId =>
      $composableBuilder(column: $table.messageId, builder: (column) => column);

  GeneratedColumnWithTypeConverter<List<String>, String> get attachmentIds =>
      $composableBuilder(
          column: $table.attachmentIds, builder: (column) => column);

  GeneratedColumn<bool> get mentionReply => $composableBuilder(
      column: $table.mentionReply, builder: (column) => column);

  GeneratedColumn<String> get attachmentInfo => $composableBuilder(
      column: $table.attachmentInfo, builder: (column) => column);
}

class $$PendingAttachmentsTableTableManager extends RootTableManager<
    _$SlimmDatabase,
    $PendingAttachmentsTable,
    PendingAttachmentRow,
    $$PendingAttachmentsTableFilterComposer,
    $$PendingAttachmentsTableOrderingComposer,
    $$PendingAttachmentsTableAnnotationComposer,
    $$PendingAttachmentsTableCreateCompanionBuilder,
    $$PendingAttachmentsTableUpdateCompanionBuilder,
    (
      PendingAttachmentRow,
      BaseReferences<_$SlimmDatabase, $PendingAttachmentsTable,
          PendingAttachmentRow>
    ),
    PendingAttachmentRow,
    PrefetchHooks Function()> {
  $$PendingAttachmentsTableTableManager(
      _$SlimmDatabase db, $PendingAttachmentsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$PendingAttachmentsTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$PendingAttachmentsTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$PendingAttachmentsTableAnnotationComposer(
                  $db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> messageId = const Value.absent(),
            Value<List<String>> attachmentIds = const Value.absent(),
            Value<bool?> mentionReply = const Value.absent(),
            Value<String?> attachmentInfo = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              PendingAttachmentsCompanion(
            messageId: messageId,
            attachmentIds: attachmentIds,
            mentionReply: mentionReply,
            attachmentInfo: attachmentInfo,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String messageId,
            required List<String> attachmentIds,
            Value<bool?> mentionReply = const Value.absent(),
            Value<String?> attachmentInfo = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              PendingAttachmentsCompanion.insert(
            messageId: messageId,
            attachmentIds: attachmentIds,
            mentionReply: mentionReply,
            attachmentInfo: attachmentInfo,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (
                    e.readTable<$PendingAttachmentsTable, PendingAttachmentRow>(
                        table),
                    BaseReferences<_$SlimmDatabase, $PendingAttachmentsTable,
                        PendingAttachmentRow>(db, table, e)
                  ))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$PendingAttachmentsTableProcessedTableManager = ProcessedTableManager<
    _$SlimmDatabase,
    $PendingAttachmentsTable,
    PendingAttachmentRow,
    $$PendingAttachmentsTableFilterComposer,
    $$PendingAttachmentsTableOrderingComposer,
    $$PendingAttachmentsTableAnnotationComposer,
    $$PendingAttachmentsTableCreateCompanionBuilder,
    $$PendingAttachmentsTableUpdateCompanionBuilder,
    (
      PendingAttachmentRow,
      BaseReferences<_$SlimmDatabase, $PendingAttachmentsTable,
          PendingAttachmentRow>
    ),
    PendingAttachmentRow,
    PrefetchHooks Function()>;
typedef $$CanvasPersonalLayoutsTableCreateCompanionBuilder
    = CanvasPersonalLayoutsCompanion Function({
  required String channelId,
  required String layout,
  required int updatedAt,
  Value<int> rowid,
});
typedef $$CanvasPersonalLayoutsTableUpdateCompanionBuilder
    = CanvasPersonalLayoutsCompanion Function({
  Value<String> channelId,
  Value<String> layout,
  Value<int> updatedAt,
  Value<int> rowid,
});

class $$CanvasPersonalLayoutsTableFilterComposer
    extends Composer<_$SlimmDatabase, $CanvasPersonalLayoutsTable> {
  $$CanvasPersonalLayoutsTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get channelId => $composableBuilder(
      column: $table.channelId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get layout => $composableBuilder(
      column: $table.layout, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnFilters(column));
}

class $$CanvasPersonalLayoutsTableOrderingComposer
    extends Composer<_$SlimmDatabase, $CanvasPersonalLayoutsTable> {
  $$CanvasPersonalLayoutsTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get channelId => $composableBuilder(
      column: $table.channelId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get layout => $composableBuilder(
      column: $table.layout, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get updatedAt => $composableBuilder(
      column: $table.updatedAt, builder: (column) => ColumnOrderings(column));
}

class $$CanvasPersonalLayoutsTableAnnotationComposer
    extends Composer<_$SlimmDatabase, $CanvasPersonalLayoutsTable> {
  $$CanvasPersonalLayoutsTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get channelId =>
      $composableBuilder(column: $table.channelId, builder: (column) => column);

  GeneratedColumn<String> get layout =>
      $composableBuilder(column: $table.layout, builder: (column) => column);

  GeneratedColumn<int> get updatedAt =>
      $composableBuilder(column: $table.updatedAt, builder: (column) => column);
}

class $$CanvasPersonalLayoutsTableTableManager extends RootTableManager<
    _$SlimmDatabase,
    $CanvasPersonalLayoutsTable,
    CanvasPersonalLayoutRow,
    $$CanvasPersonalLayoutsTableFilterComposer,
    $$CanvasPersonalLayoutsTableOrderingComposer,
    $$CanvasPersonalLayoutsTableAnnotationComposer,
    $$CanvasPersonalLayoutsTableCreateCompanionBuilder,
    $$CanvasPersonalLayoutsTableUpdateCompanionBuilder,
    (
      CanvasPersonalLayoutRow,
      BaseReferences<_$SlimmDatabase, $CanvasPersonalLayoutsTable,
          CanvasPersonalLayoutRow>
    ),
    CanvasPersonalLayoutRow,
    PrefetchHooks Function()> {
  $$CanvasPersonalLayoutsTableTableManager(
      _$SlimmDatabase db, $CanvasPersonalLayoutsTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$CanvasPersonalLayoutsTableFilterComposer(
                  $db: db, $table: table),
          createOrderingComposer: () =>
              $$CanvasPersonalLayoutsTableOrderingComposer(
                  $db: db, $table: table),
          createComputedFieldComposer: () =>
              $$CanvasPersonalLayoutsTableAnnotationComposer(
                  $db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> channelId = const Value.absent(),
            Value<String> layout = const Value.absent(),
            Value<int> updatedAt = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              CanvasPersonalLayoutsCompanion(
            channelId: channelId,
            layout: layout,
            updatedAt: updatedAt,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String channelId,
            required String layout,
            required int updatedAt,
            Value<int> rowid = const Value.absent(),
          }) =>
              CanvasPersonalLayoutsCompanion.insert(
            channelId: channelId,
            layout: layout,
            updatedAt: updatedAt,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (
                    e.readTable<$CanvasPersonalLayoutsTable,
                        CanvasPersonalLayoutRow>(table),
                    BaseReferences<_$SlimmDatabase, $CanvasPersonalLayoutsTable,
                        CanvasPersonalLayoutRow>(db, table, e)
                  ))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$CanvasPersonalLayoutsTableProcessedTableManager
    = ProcessedTableManager<
        _$SlimmDatabase,
        $CanvasPersonalLayoutsTable,
        CanvasPersonalLayoutRow,
        $$CanvasPersonalLayoutsTableFilterComposer,
        $$CanvasPersonalLayoutsTableOrderingComposer,
        $$CanvasPersonalLayoutsTableAnnotationComposer,
        $$CanvasPersonalLayoutsTableCreateCompanionBuilder,
        $$CanvasPersonalLayoutsTableUpdateCompanionBuilder,
        (
          CanvasPersonalLayoutRow,
          BaseReferences<_$SlimmDatabase, $CanvasPersonalLayoutsTable,
              CanvasPersonalLayoutRow>
        ),
        CanvasPersonalLayoutRow,
        PrefetchHooks Function()>;
typedef $$StoreOwnersTableCreateCompanionBuilder = StoreOwnersCompanion
    Function({
  Value<int> slot,
  required String userId,
});
typedef $$StoreOwnersTableUpdateCompanionBuilder = StoreOwnersCompanion
    Function({
  Value<int> slot,
  Value<String> userId,
});

class $$StoreOwnersTableFilterComposer
    extends Composer<_$SlimmDatabase, $StoreOwnersTable> {
  $$StoreOwnersTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<int> get slot => $composableBuilder(
      column: $table.slot, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get userId => $composableBuilder(
      column: $table.userId, builder: (column) => ColumnFilters(column));
}

class $$StoreOwnersTableOrderingComposer
    extends Composer<_$SlimmDatabase, $StoreOwnersTable> {
  $$StoreOwnersTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<int> get slot => $composableBuilder(
      column: $table.slot, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get userId => $composableBuilder(
      column: $table.userId, builder: (column) => ColumnOrderings(column));
}

class $$StoreOwnersTableAnnotationComposer
    extends Composer<_$SlimmDatabase, $StoreOwnersTable> {
  $$StoreOwnersTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<int> get slot =>
      $composableBuilder(column: $table.slot, builder: (column) => column);

  GeneratedColumn<String> get userId =>
      $composableBuilder(column: $table.userId, builder: (column) => column);
}

class $$StoreOwnersTableTableManager extends RootTableManager<
    _$SlimmDatabase,
    $StoreOwnersTable,
    StoreOwnerRow,
    $$StoreOwnersTableFilterComposer,
    $$StoreOwnersTableOrderingComposer,
    $$StoreOwnersTableAnnotationComposer,
    $$StoreOwnersTableCreateCompanionBuilder,
    $$StoreOwnersTableUpdateCompanionBuilder,
    (
      StoreOwnerRow,
      BaseReferences<_$SlimmDatabase, $StoreOwnersTable, StoreOwnerRow>
    ),
    StoreOwnerRow,
    PrefetchHooks Function()> {
  $$StoreOwnersTableTableManager(_$SlimmDatabase db, $StoreOwnersTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$StoreOwnersTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$StoreOwnersTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$StoreOwnersTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<int> slot = const Value.absent(),
            Value<String> userId = const Value.absent(),
          }) =>
              StoreOwnersCompanion(
            slot: slot,
            userId: userId,
          ),
          createCompanionCallback: ({
            Value<int> slot = const Value.absent(),
            required String userId,
          }) =>
              StoreOwnersCompanion.insert(
            slot: slot,
            userId: userId,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (
                    e.readTable<$StoreOwnersTable, StoreOwnerRow>(table),
                    BaseReferences<_$SlimmDatabase, $StoreOwnersTable,
                        StoreOwnerRow>(db, table, e)
                  ))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$StoreOwnersTableProcessedTableManager = ProcessedTableManager<
    _$SlimmDatabase,
    $StoreOwnersTable,
    StoreOwnerRow,
    $$StoreOwnersTableFilterComposer,
    $$StoreOwnersTableOrderingComposer,
    $$StoreOwnersTableAnnotationComposer,
    $$StoreOwnersTableCreateCompanionBuilder,
    $$StoreOwnersTableUpdateCompanionBuilder,
    (
      StoreOwnerRow,
      BaseReferences<_$SlimmDatabase, $StoreOwnersTable, StoreOwnerRow>
    ),
    StoreOwnerRow,
    PrefetchHooks Function()>;
typedef $$SavedCopiesTableCreateCompanionBuilder = SavedCopiesCompanion
    Function({
  required String messageId,
  required String channelId,
  required int savedAt,
  required String body,
  Value<int> rowid,
});
typedef $$SavedCopiesTableUpdateCompanionBuilder = SavedCopiesCompanion
    Function({
  Value<String> messageId,
  Value<String> channelId,
  Value<int> savedAt,
  Value<String> body,
  Value<int> rowid,
});

class $$SavedCopiesTableFilterComposer
    extends Composer<_$SlimmDatabase, $SavedCopiesTable> {
  $$SavedCopiesTableFilterComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnFilters<String> get messageId => $composableBuilder(
      column: $table.messageId, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get channelId => $composableBuilder(
      column: $table.channelId, builder: (column) => ColumnFilters(column));

  ColumnFilters<int> get savedAt => $composableBuilder(
      column: $table.savedAt, builder: (column) => ColumnFilters(column));

  ColumnFilters<String> get body => $composableBuilder(
      column: $table.body, builder: (column) => ColumnFilters(column));
}

class $$SavedCopiesTableOrderingComposer
    extends Composer<_$SlimmDatabase, $SavedCopiesTable> {
  $$SavedCopiesTableOrderingComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  ColumnOrderings<String> get messageId => $composableBuilder(
      column: $table.messageId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get channelId => $composableBuilder(
      column: $table.channelId, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<int> get savedAt => $composableBuilder(
      column: $table.savedAt, builder: (column) => ColumnOrderings(column));

  ColumnOrderings<String> get body => $composableBuilder(
      column: $table.body, builder: (column) => ColumnOrderings(column));
}

class $$SavedCopiesTableAnnotationComposer
    extends Composer<_$SlimmDatabase, $SavedCopiesTable> {
  $$SavedCopiesTableAnnotationComposer({
    required super.$db,
    required super.$table,
    super.joinBuilder,
    super.$addJoinBuilderToRootComposer,
    super.$removeJoinBuilderFromRootComposer,
  });
  GeneratedColumn<String> get messageId =>
      $composableBuilder(column: $table.messageId, builder: (column) => column);

  GeneratedColumn<String> get channelId =>
      $composableBuilder(column: $table.channelId, builder: (column) => column);

  GeneratedColumn<int> get savedAt =>
      $composableBuilder(column: $table.savedAt, builder: (column) => column);

  GeneratedColumn<String> get body =>
      $composableBuilder(column: $table.body, builder: (column) => column);
}

class $$SavedCopiesTableTableManager extends RootTableManager<
    _$SlimmDatabase,
    $SavedCopiesTable,
    SavedCopyRow,
    $$SavedCopiesTableFilterComposer,
    $$SavedCopiesTableOrderingComposer,
    $$SavedCopiesTableAnnotationComposer,
    $$SavedCopiesTableCreateCompanionBuilder,
    $$SavedCopiesTableUpdateCompanionBuilder,
    (
      SavedCopyRow,
      BaseReferences<_$SlimmDatabase, $SavedCopiesTable, SavedCopyRow>
    ),
    SavedCopyRow,
    PrefetchHooks Function()> {
  $$SavedCopiesTableTableManager(_$SlimmDatabase db, $SavedCopiesTable table)
      : super(TableManagerState(
          db: db,
          table: table,
          createFilteringComposer: () =>
              $$SavedCopiesTableFilterComposer($db: db, $table: table),
          createOrderingComposer: () =>
              $$SavedCopiesTableOrderingComposer($db: db, $table: table),
          createComputedFieldComposer: () =>
              $$SavedCopiesTableAnnotationComposer($db: db, $table: table),
          updateCompanionCallback: ({
            Value<String> messageId = const Value.absent(),
            Value<String> channelId = const Value.absent(),
            Value<int> savedAt = const Value.absent(),
            Value<String> body = const Value.absent(),
            Value<int> rowid = const Value.absent(),
          }) =>
              SavedCopiesCompanion(
            messageId: messageId,
            channelId: channelId,
            savedAt: savedAt,
            body: body,
            rowid: rowid,
          ),
          createCompanionCallback: ({
            required String messageId,
            required String channelId,
            required int savedAt,
            required String body,
            Value<int> rowid = const Value.absent(),
          }) =>
              SavedCopiesCompanion.insert(
            messageId: messageId,
            channelId: channelId,
            savedAt: savedAt,
            body: body,
            rowid: rowid,
          ),
          withReferenceMapper: (p0) => p0
              .map((e) => (
                    e.readTable<$SavedCopiesTable, SavedCopyRow>(table),
                    BaseReferences<_$SlimmDatabase, $SavedCopiesTable,
                        SavedCopyRow>(db, table, e)
                  ))
              .toList(),
          prefetchHooksCallback: null,
        ));
}

typedef $$SavedCopiesTableProcessedTableManager = ProcessedTableManager<
    _$SlimmDatabase,
    $SavedCopiesTable,
    SavedCopyRow,
    $$SavedCopiesTableFilterComposer,
    $$SavedCopiesTableOrderingComposer,
    $$SavedCopiesTableAnnotationComposer,
    $$SavedCopiesTableCreateCompanionBuilder,
    $$SavedCopiesTableUpdateCompanionBuilder,
    (
      SavedCopyRow,
      BaseReferences<_$SlimmDatabase, $SavedCopiesTable, SavedCopyRow>
    ),
    SavedCopyRow,
    PrefetchHooks Function()>;

class $SlimmDatabaseManager {
  final _$SlimmDatabase _db;
  $SlimmDatabaseManager(this._db);
  $$ChannelsTableTableManager get channels =>
      $$ChannelsTableTableManager(_db, _db.channels);
  $$MessagesTableTableManager get messages =>
      $$MessagesTableTableManager(_db, _db.messages);
  $$ChannelCategoriesTableTableManager get channelCategories =>
      $$ChannelCategoriesTableTableManager(_db, _db.channelCategories);
  $$ChannelDraftsTableTableManager get channelDrafts =>
      $$ChannelDraftsTableTableManager(_db, _db.channelDrafts);
  $$PendingAttachmentsTableTableManager get pendingAttachments =>
      $$PendingAttachmentsTableTableManager(_db, _db.pendingAttachments);
  $$CanvasPersonalLayoutsTableTableManager get canvasPersonalLayouts =>
      $$CanvasPersonalLayoutsTableTableManager(_db, _db.canvasPersonalLayouts);
  $$StoreOwnersTableTableManager get storeOwners =>
      $$StoreOwnersTableTableManager(_db, _db.storeOwners);
  $$SavedCopiesTableTableManager get savedCopies =>
      $$SavedCopiesTableTableManager(_db, _db.savedCopies);
}
