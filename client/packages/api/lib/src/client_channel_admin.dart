// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';

/// The channel fields one [SlimmApiChannelAdmin.updateChannel] call changes;
/// a null field is left alone.
class ChannelUpdate {
  const ChannelUpdate({
    this.name,
    this.topic,
    this.slowModeSeconds,
    this.joinMuted,
    this.callEncrypted,
    this.defaultNotification,
    this.createsRooms,
    this.userLimit,
    this.canvasEnabled,
    this.voiceEnabled,
    this.discardCanvas,
  });

  final String? name;
  final String? topic;
  final int? slowModeSeconds;
  final bool? joinMuted;

  /// Whether the next calls are end-to-end encrypted; a running one keeps what it is.
  final bool? callEncrypted;
  final NotificationPreference? defaultNotification;
  final bool? createsRooms;
  final int? userLimit;

  /// A voice channel's board on or off.
  final bool? canvasEnabled;

  /// A canvas channel's call on or off.
  final bool? voiceEnabled;

  /// With the canvas off: remove everything on the hidden board.
  final bool? discardCanvas;
}

/// Channel renaming, deletion and reordering, plus channel-category CRUD:
/// the rest of the `channels` tag that [SlimmApi.listChannels] and
/// [SlimmApi.createChannel] do not cover. See
/// docs/decisions/0006-channel-categories.md for the category half.
extension SlimmApiChannelAdmin on SlimmApi {
  /// Renames a channel, replaces its topic, and/or sets its slow-mode
  /// interval. Requires MANAGE_CHANNELS at the deployment level, the same
  /// check creating a channel uses. At least one of [ChannelUpdate.name], [ChannelUpdate.topic],
  /// [ChannelUpdate.slowModeSeconds], [ChannelUpdate.joinMuted] and [ChannelUpdate.defaultNotification] must be given; a blank or whitespace-only [ChannelUpdate.topic]
  /// clears it back to none rather than storing an empty string.
  /// [ChannelUpdate.slowModeSeconds] of 0 turns slow mode off; the server refuses, rather
  /// than clamps, a value outside 0 to 21600 (six hours). [ChannelUpdate.joinMuted] sets
  /// whether joining a voice channel starts with the mic off.
  /// [ChannelUpdate.defaultNotification] sets what members with no choice of their own get;
  /// their own choices are never rewritten.
  Future<Channel> updateChannel(String channelId, ChannelUpdate update) async {
    final ChannelUpdate(
      :name,
      :topic,
      :slowModeSeconds,
      :joinMuted,
      :callEncrypted,
      :defaultNotification,
      :createsRooms,
      :userLimit,
      :canvasEnabled,
      :voiceEnabled,
      :discardCanvas,
    ) = update;
    final json = await send(
      'PATCH',
      '/channels/$channelId',
      body: {
        if (name != null) 'name': name,
        if (topic != null) 'topic': topic,
        if (slowModeSeconds != null) 'slow_mode_seconds': slowModeSeconds,
        if (joinMuted != null) 'join_muted': joinMuted,
        if (callEncrypted != null) 'call_encrypted': callEncrypted,
        if (defaultNotification != null)
          'default_notification': defaultNotification.wire,
        if (createsRooms != null) 'creates_rooms': createsRooms,
        if (userLimit != null) 'user_limit': userLimit,
        if (canvasEnabled != null) 'canvas_enabled': canvasEnabled,
        if (voiceEnabled != null) 'voice_enabled': voiceEnabled,
        if (discardCanvas ?? false) 'discard_canvas': true,
      },
    );
    return Channel.fromJson(json as Map<String, dynamic>);
  }

  /// Soft-deletes a channel. Requires MANAGE_CHANNELS. Refused if this is the
  /// deployment's last live channel, since a deployment with zero channels
  /// has nowhere for anyone to land. Deleting an already-deleted channel is
  /// not an error.
  Future<void> deleteChannel(String channelId) =>
      send('DELETE', '/channels/$channelId', expectNoContent: true);

  /// The caller's effective permission bitmask in this one channel: the
  /// per-channel sibling of `Me.permissions`. Already resolved through
  /// thread and DM handling with any timeout subtracted, and masked to zero
  /// whenever the caller lacks VIEW_CHANNEL here - including for a channel
  /// that does not exist at all, so this can never be used to probe for a
  /// channel's existence. See docs/decisions/0011-per-channel-permissions.md.
  Future<int> getChannelPermissions(String channelId) async {
    final json = await send('GET', '/channels/$channelId/permissions');
    return (json as Map<String, dynamic>)['permissions'] as int;
  }

  /// The channels [userId]'s own overwrite hides from them, among those the caller could give back.
  Future<List<String>> getMemberHiddenChannels(String userId) async {
    final json = await send('GET', '/members/$userId/hidden-channels');
    return ((json as Map<String, dynamic>)['channel_ids'] as List<dynamic>)
        .cast<String>();
  }

  /// Sets the deployment's channel order and category placement. Requires
  /// MANAGE_CHANNELS. [groups] must, flattened, name exactly the live,
  /// non-DM, non-thread channel ids - no more, no fewer, no repeats - and
  /// every non-null `categoryId` it names must be a live category; a wrong
  /// or partial submission is refused with a 400 naming what was wrong
  /// rather than silently leaving a gap. Deployment-wide, not a per-device
  /// preference: everyone sees the same order. Returns every live, non-DM
  /// channel in its new arrangement.
  Future<List<Channel>> reorderChannels(List<ChannelOrderGroup> groups) async {
    final json = await send(
      'PUT',
      '/channels/order',
      body: {
        'categories': groups.map((g) => g.toJson()).toList(growable: false),
      },
    );
    return (json as List<dynamic>)
        .map((c) => Channel.fromJson(c as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// The categories the caller can see, in tree order: all for MANAGE_CHANNELS, else those
  /// holding a channel they can view plus each such sub-category's parent.
  Future<List<ChannelCategory>> listCategories() async {
    final json = await send('GET', '/categories');
    return (json as List<dynamic>)
        .map((c) => ChannelCategory.fromJson(c as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Creates a category after its siblings, under the top-level [parentId] when given.
  /// Requires MANAGE_CHANNELS; [id] is a client UUIDv7 that makes a retry idempotent.
  Future<ChannelCategory> createCategory(
    String name, {
    String? id,
    String? parentId,
  }) async {
    final json = await send(
      'POST',
      '/categories',
      body: {
        if (id != null) 'id': id,
        'name': name,
        if (parentId != null) 'parent_id': parentId,
      },
    );
    return ChannelCategory.fromJson(json as Map<String, dynamic>);
  }

  /// Files a category under the top-level [parentId], or at the top level for null,
  /// after its new siblings unless [position] says where. A third level is a 409.
  Future<ChannelCategory> moveCategory({
    required String categoryId,
    required String? parentId,
    int? position,
  }) async {
    final json = await send(
      'PATCH',
      '/categories/$categoryId',
      body: {
        'parent_id': parentId,
        if (position != null) 'position': position,
      },
    );
    return ChannelCategory.fromJson(json as Map<String, dynamic>);
  }

  /// Sets the whole category arrangement, naming every live category once; every
  /// non-null parent must be in the top-level group. Answers the tree in order.
  Future<List<ChannelCategory>> reorderCategories(
    List<CategoryOrderGroup> groups,
  ) async {
    final json = await send(
      'PUT',
      '/categories/order',
      body: {
        'groups': groups.map((g) => g.toJson()).toList(growable: false),
      },
    );
    return (json as List<dynamic>)
        .map((c) => ChannelCategory.fromJson(c as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Renames and/or repositions a category. At least one of [ChannelUpdate.name] and
  /// [position] must be given. Requires MANAGE_CHANNELS.
  Future<ChannelCategory> updateCategory({
    required String categoryId,
    String? name,
    int? position,
  }) async {
    final json = await send(
      'PATCH',
      '/categories/$categoryId',
      body: {
        if (name != null) 'name': name,
        if (position != null) 'position': position,
      },
    );
    return ChannelCategory.fromJson(json as Map<String, dynamic>);
  }

  /// Soft-deletes a category, moving its contents up one level. Requires
  /// MANAGE_CHANNELS; deleting one already gone is not an error.
  Future<void> deleteCategory(String categoryId) =>
      send('DELETE', '/categories/$categoryId', expectNoContent: true);

  /// This channel's own retention window ([ChannelRetention.days] null while
  /// it follows the Space) and the Space's. Requires MANAGE_SERVER.
  Future<ChannelRetention> channelRetention(String channelId) async =>
      ChannelRetention._fromJson(
        await send('GET', '/channels/$channelId/retention'),
      );

  /// Sets the channel's own window, or clears it with null so it follows the
  /// Space again; 0 keeps the channel forever.
  Future<ChannelRetention> setChannelRetention(
    String channelId,
    int? days,
  ) async =>
      ChannelRetention._fromJson(
        await send(
          'PUT',
          '/channels/$channelId/retention',
          body: {'retention_days': days},
        ),
      );

  /// How many live messages in this channel and its threads a window of
  /// [days] would prune now.
  Future<int> previewChannelRetention(String channelId, int days) async {
    final json = await send(
      'GET',
      '/channels/$channelId/retention/preview',
      query: {'days': '$days'},
    );
    return (json as Map<String, dynamic>)['messages'] as int;
  }
}

/// A channel's own retention window beside the Space's.
class ChannelRetention {
  const ChannelRetention({required this.days, required this.spaceDays});

  factory ChannelRetention._fromJson(Object? json) {
    final map = json as Map<String, dynamic>;
    return ChannelRetention(
      days: map['retention_days'] as int?,
      spaceDays: map['space_retention_days'] as int,
    );
  }

  /// The channel's own window in days, null while it follows the Space; 0
  /// keeps it forever.
  final int? days;

  /// The Space window the channel follows when [days] is null.
  final int spaceDays;
}
