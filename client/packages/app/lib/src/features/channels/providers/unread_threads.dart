// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The threads with replies this account has not read, which the channel list
/// shows under their channels. The server decides which; see
/// docs/decisions/0005-threads.md.
library;

import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import '../../../sync/providers/sync_settling.dart';
import '../../../sync/providers/sync_status.dart';
import '../../members/providers/blocks_controller.dart';
import '../../messages/providers/repost_blocks.dart';
import '../../messages/providers/unread_indicator_rules.dart';
import '../../settings/providers/notification_sound_rules.dart';
import 'threads.dart';

/// How long a burst of replies settles before the list is read again.
const unreadThreadsSettle = Duration(milliseconds: 400);

/// The least time between two reads that replies alone ask for: every reply in
/// a busy Space reaches everybody in it.
const unreadThreadsRest = Duration(seconds: 3);

/// Every applied server frame, handed on by the sync applier. Watching it, unlike
/// the live event stream, never brings the sync connection up.
final threadEventsProvider = Provider<StreamController<api.ServerEvent>>((ref) {
  final frames = StreamController<api.ServerEvent>.broadcast();
  ref.onDispose(frames.close);
  return frames;
});

final unreadThreadsProvider = FutureProvider<List<api.UnreadThread>>((ref) {
  followSession(ref);
  final asked = clock.now();
  // Null while the answer is under way, when any thread may turn out to be in it.
  Set<String>? threads;
  Set<String>? parents;
  bool listed(Set<String>? ids, String id) => ids?.contains(id) ?? true;
  Timer? settle;
  Timer? later;
  void readAgain() => settle ??= Timer(unreadThreadsSettle, ref.invalidateSelf);
  void readForReply() {
    final rest = unreadThreadsRest - clock.now().difference(asked);
    if (rest <= unreadThreadsSettle) return readAgain();
    later ??= Timer(rest, ref.invalidateSelf);
  }

  final frames = ref.watch(threadEventsProvider).stream.listen((event) {
    switch (event) {
      case api.ThreadUpdated():
        readForReply();
      case api.ReadStateChanged(:final channelId)
          when listed(threads, channelId):
      case api.MessageEdited(:final message) when listed(parents, message.id):
      case api.MessageDeleted(:final channelId, :final messageId)
          when listed(threads, channelId) || listed(parents, messageId):
      case api.BlocksChanged():
        readAgain();
      default:
    }
  });
  // A reconnect may have missed frames.
  ref.listen(syncResyncProvider, (_, _) => ref.invalidateSelf());
  ref.onDispose(() {
    settle?.cancel();
    later?.cancel();
    unawaited(frames.cancel());
  });
  void holds(List<api.UnreadThread> list) {
    threads = {for (final t in list) t.id};
    parents = {for (final t in list) t.parentMessageId};
  }

  final client = ref.watch(apiProvider);
  return syncSettled(ref)
      .then((_) => client.listUnreadThreads())
      .then(
        (list) {
          holds(list);
          return list;
        },
        onError: (Object error, StackTrace stack) {
          holds(const []);
          Error.throwWithStackTrace(error, stack);
        },
      );
});

/// [unreadThreadsProvider] by channel, newest first, without the threads under a message
/// a blocked person wrote, or a bot re-posted for them.
final unreadThreadsByChannelProvider =
    Provider<Map<String, List<api.UnreadThread>>>((ref) {
      final blocked = ref.watch(blocksProvider.select((s) => s.ids));
      final reposts = ref.watch(blockedRepostIdsProvider);
      final byChannel = <String, List<api.UnreadThread>>{};
      for (final thread
          in ref.watch(unreadThreadsProvider).valueOrNull ??
              const <api.UnreadThread>[]) {
        if (blocked.contains(thread.parentAuthorId) ||
            reposts.contains(thread.parentMessageId)) {
          continue;
        }
        (byChannel[thread.parentChannelId] ??= []).add(thread);
      }
      return byChannel;
    });

/// The open thread [threadId] as a row with nothing new in it, so it stays in
/// the list while it is read. Null until its channel is known.
final openRailThreadProvider = Provider.autoDispose
    .family<api.UnreadThread?, String>((ref, threadId) {
      final parent = ref.watch(threadParentProvider(threadId)).valueOrNull;
      final channelId = parent?.parentChannelId;
      final messageId = parent?.parentMessageId;
      if (parent == null || channelId == null || messageId == null) return null;
      return api.UnreadThread(
        id: threadId,
        parentChannelId: channelId,
        parentMessageId: messageId,
        parentContent: parent.parentContent ?? '',
        parentAuthorId: parent.parentAuthorId,
        unreadCount: 0,
        mentionCount: 0,
        firstUnreadMessageId: '',
        latestSeq: 0,
        lastReplyAt: 0,
        copiedMentions: parent.copiedMentions,
      );
    });

/// What a row under a channel draws for one thread: its own mute or the
/// channel's, whichever is quieter, decides as it does for a channel.
UnreadIndicator threadIndicator(
  api.UnreadThread thread, {
  required api.NotificationPreference? threadOverride,
  required api.NotificationPreference? channelOverride,
}) => unreadIndicatorFor(
  channelOverride: stricterPreference(channelOverride, threadOverride),
  isDm: false,
  unread: thread.unreadCount > 0,
  mentioned: thread.mentionCount > 0,
  manuallyUnread: false,
);
