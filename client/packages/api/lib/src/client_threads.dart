// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';
import 'models.dart';
import 'client.dart';
import 'client_transport.dart';
import 'exceptions.dart';

/// Opening a thread: the one call `openThread` needs, split out of
/// `client_messages.dart` to keep that file under the review budget, the
/// same reason `client_channel_admin.dart` exists.
extension SlimmApiThreads on SlimmApi {
  /// Opens (or reuses) the thread hanging off a message. Idempotent per
  /// message: a second call for the same message, by anyone who can already
  /// see it, returns the same channel. Requires VIEW_CHANNEL and
  /// SEND_MESSAGES in [channelId], the same bits [SlimmApiMessages.sendMessage]
  /// itself needs there - starting a thread is a way of sending, not a way
  /// of managing the channel. Refused if [messageId] is itself inside a
  /// thread; nesting is not supported.
  Future<Channel> openThread({
    required String channelId,
    required String messageId,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/messages/$messageId/thread',
    );
    return Channel.fromJson(json as Map<String, dynamic>);
  }

  /// What [channelId] is a thread's own channel hangs off, if it is one -
  /// the lookup a thread panel opened cold (a deep link, a reload, or a
  /// notification) needs, since none of those ever went through
  /// [openThread] on this device and so never learned the parent any other
  /// way. Masked to all-null exactly like [SlimmApiChannelAdmin
  /// .getChannelPermissions], so this can never be used to probe whether an
  /// unviewable channel exists. See docs/decisions/0011-per-channel-permissions.md.
  Future<ThreadParent> getThreadParent(String channelId) async {
    final json = await send('GET', '/channels/$channelId/thread-parent');
    return ThreadParent.fromJson(json as Map<String, dynamic>);
  }

  /// Every live thread hanging off a message in [channelId], newest activity
  /// first. Requires only VIEW_CHANNEL there, checked once: a thread's own
  /// visibility always resolves to its parent's, so this cannot be reached
  /// for a channel the caller cannot already view.
  Future<List<ThreadListItem>> listThreads(String channelId) async {
    final json = await send('GET', '/channels/$channelId/threads');
    return (json as List<dynamic>)
        .map((row) => ThreadListItem.fromJson(row as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// The threads with replies this account has not read, across every channel
  /// it sees, newest first. Empty from a server without the route.
  Future<List<UnreadThread>> listUnreadThreads() async {
    try {
      final json = await send('GET', '/threads/unread');
      return (json as List<dynamic>)
          .map((row) => UnreadThread.fromJson(row as Map<String, dynamic>))
          .toList(growable: false);
    } on NotFoundException {
      return const [];
    }
  }

  /// Starts a private thread under the text channel [channelId]: a channel
  /// only its members see, with the caller as the first. Safe to repeat with
  /// the same [id].
  Future<Channel> createPrivateThread(
    String channelId, {
    required String id,
    required String name,
    int slowModeSeconds = 0,
    bool invitable = true,
  }) async {
    final json = await send(
      'POST',
      '/channels/$channelId/private-threads',
      body: {
        'id': id,
        'name': name,
        'slow_mode_seconds': slowModeSeconds,
        'invitable': invitable,
      },
    );
    return Channel.fromJson(json as Map<String, dynamic>);
  }

  /// Whether the thread [channelId] is locked.
  Future<ThreadLock> getThreadLock(String channelId) async {
    final json = await send('GET', '/channels/$channelId/thread-lock');
    return ThreadLock.fromJson(json as Map<String, dynamic>);
  }

  /// Locks or unlocks the thread [channelId]: while locked, only holders of
  /// MANAGE_CHANNELS write in it. Requires that bit. [invitable] is for a
  /// private thread: whether everybody in it may bring in others.
  Future<void> setThreadLock(
    String channelId, {
    required bool locked,
    bool? invitable,
  }) =>
      send(
        'PUT',
        '/channels/$channelId/thread-lock',
        body: {
          'locked': locked,
          if (invitable != null) 'invitable': invitable,
        },
        expectNoContent: true,
      );

  /// Who is in the thread [channelId] and so told of its replies.
  Future<List<ThreadMember>> listThreadMembers(String channelId) async {
    final json = await send('GET', '/channels/$channelId/thread-members');
    return (json as List<dynamic>)
        .map((row) => ThreadMember.fromJson(row as Map<String, dynamic>))
        .toList(growable: false);
  }

  /// Joins the thread [channelId], or brings in somebody who sees it already.
  Future<void> addThreadMember(String channelId, String userId) => send(
        'PUT',
        '/channels/$channelId/thread-members/$userId',
        expectNoContent: true,
      );

  /// Leaves the thread [channelId]; taking out another needs MANAGE_CHANNELS.
  Future<void> removeThreadMember(String channelId, String userId) => send(
        'DELETE',
        '/channels/$channelId/thread-members/$userId',
        expectNoContent: true,
      );
}
