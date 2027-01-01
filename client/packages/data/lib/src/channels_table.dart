// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The local database's channel table.
library;

import 'package:drift/drift.dart';
import 'package:slimm_api/api.dart' show DiscordLinkMode;

/// Locally cached channels.
class Channels extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get kind => text()();
  IntColumn get createdAt => integer()();

  /// A one-line header shown beside the name. Null for no topic.
  TextColumn get topic => text().nullable()();

  /// The highest `seq` this client holds for the channel: the sync cursor.
  IntColumn get cursor => integer().withDefault(const Constant(0))();

  /// The highest `seq` among this channel's messages still standing here, which unlike [cursor] falls back when that message is deleted.
  /// Null on a row written before it was tracked; read it through `standingSeq`.
  IntColumn get liveSeq => integer().nullable()();

  /// How far the user has read, mirrored from the server.
  IntColumn get lastReadSeq => integer().withDefault(const Constant(0))();

  /// The highest `seq` of a message in this channel that mentioned the
  /// caller: advanced by [MessageStore.applyMessage] whenever an applied
  /// `api.Message` carries `mentionsMe`, and walked back to the newest mention
  /// still held when that message is deleted. `mentionedSeq > lastReadSeq` is
  /// the rail's unread-mention flag, beside `standingSeq > lastReadSeq` for the
  /// plain dot - see `rail_channel.dart`.
  IntColumn get mentionedSeq => integer().withDefault(const Constant(0))();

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
  BoolColumn get manuallyUnread => boolean().nullable()();

  /// Whether this is the caller's own personal space, set only by
  /// `channelFromDm` from `dm.user.id == selfId` - never from `name`, which
  /// is a display string another member's own display name can collide with.
  BoolColumn get isPersonalSpace =>
      boolean().withDefault(const Constant(false))();

  /// The other user in this DM, set only by `channelFromDm`. Null for a
  /// non-DM channel, and for a DM row cached before this column existed
  /// until the next channel refresh replaces it.
  TextColumn get dmParticipantId => text().nullable()();

  /// Every participant id of a group DM, comma-joined, the caller included.
  /// Null for a pair and for any non-DM channel; set only by `channelFromDm`.
  TextColumn get dmMemberIds => text().nullable()();

  /// Sort key among the deployment's live, non-DM channels: lower sorts
  /// first, mirroring the server's `channels.position`. Deployment-wide, set
  /// by a manager's drag, not a per-device preference. Meaningless for a DM,
  /// which is never reordered by it.
  IntColumn get position => integer().withDefault(const Constant(0))();

  /// The highest message-op `seq` this client has applied for the channel.
  ///
  /// Nullable, and the nullability is the whole mechanism: null means "I hold
  /// no op cursor, adopt whatever head the next response reports", and there
  /// is no in-band integer that could mean that. Zero means "I am caught up
  /// with a stream that has never had an op", which is a different claim.
  /// A reset clears it back to null rather than lowering it to zero, or the
  /// client asks from 0 forever against a server that has swept.
  IntColumn get opCursor => integer().nullable()();

  /// The message this channel is a thread of, or null for an ordinary
  /// channel. Set only by [MessageStore.upsertChannels]'s callers when they
  /// already hold an `api.Channel` carrying it - see
  /// `providers/threads.dart`. Never used to derive [kind] or overwrites;
  /// it exists locally only so a thread row can be told apart from an
  /// ordinary one when deciding what the rail shows and what a full channel
  /// refresh may prune.
  TextColumn get parentMessageId => text().nullable()();

  /// The channel this one is a private thread of, or null for any other. Such
  /// a thread is listed and drawn like a channel, yet follows that one's
  /// notification settings and concerns only those who are in it.
  TextColumn get privateUnder => text().nullable()();

  /// The rail section this channel is filed under, or null for
  /// uncategorised. Decides placement only, mirroring the server's
  /// `channels.category_id` - see docs/decisions/0006-channel-categories.md.
  /// Not a foreign key here: [ChannelCategories] is replaced on its own path
  /// ([MessageStore.replaceCategories]), never joined against this table for
  /// referential integrity, the same reason `dmParticipantId` names a user
  /// id with no local `Users` table to reference.
  TextColumn get categoryId => text().nullable()();

  /// The minimum interval, in seconds, a non-`MANAGE_CHANNELS` member must
  /// wait between their own messages here, mirroring the server's
  /// `channels.slow_mode_seconds`. 0 means off, and is also what every
  /// existing row defaults to on upgrade until the next channel refresh
  /// fills in the real value.
  IntColumn get slowModeSeconds => integer().withDefault(const Constant(0))();

  /// `channels.join_muted`: joining this voice channel starts with the mic
  /// off. False for every existing row until the next channel refresh.
  BoolColumn get joinMuted => boolean().withDefault(const Constant(false))();

  /// `channels.default_notification`: what a member with no choice of their
  /// own gets here. Null reads as 'everything', as for every row until the
  /// next channel refresh.
  TextColumn get defaultNotification => text().nullable()();

  /// Temporary voice rooms (decision 0065), nullable so an existing row and
  /// a row built in code read as "not a lobby, no limit, not a room".
  BoolColumn get createsRooms => boolean().nullable()();

  /// Whether this channel has a board and a call, as the server computed
  /// them. Null for an older server, which reads as the old kind rule.
  BoolColumn get canvasEnabled => boolean().nullable()();
  BoolColumn get voiceEnabled => boolean().nullable()();
  IntColumn get userLimit => integer().nullable()();
  TextColumn get roomOwnerId => text().nullable()();
  TextColumn get roomLobbyId => text().nullable()();
  BoolColumn get roomLocked => boolean().nullable()();

  /// Whether `@everyone` lacks VIEW_CHANNEL here, mirroring the server's
  /// `channels.restricted` - null for a server too old to send it, which
  /// reads the same as false: nothing here claims a channel is public that
  /// this client cannot actually vouch for.
  BoolColumn get restricted => boolean().nullable()();

  /// How the channel keeps up with Discord; null where it does not.
  TextColumn get discordSync => textEnum<DiscordLinkMode>().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}
