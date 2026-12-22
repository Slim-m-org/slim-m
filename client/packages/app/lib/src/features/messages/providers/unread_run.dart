// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The messages a channel got since the reader last read it, for the Unreads view.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag, SlimmApiMessages;
import 'package:slimm_data/data.dart';

import '../../../providers/cache_for.dart';
import '../../../providers/providers.dart';
import '../../members/providers/blocks_controller.dart';
import 'message_extras.dart';
import 'repost_blocks.dart';

/// Newest unread messages shown under one channel; the rest are counted, not drawn.
const unreadRunLimit = 12;

/// One channel and the read marker its run is measured from.
typedef UnreadRunKey = ({String channelId, int lastReadSeq});

/// A channel's unread run with the messages of blocked members left out.
class UnreadRun {
  const UnreadRun({this.messages = const [], this.blocked = 0});

  /// The newest [unreadRunLimit] visible messages, oldest first.
  final List<Message> messages;

  /// Held unread messages dropped because of a block, so they are not counted as "earlier".
  final int blocked;
}

/// The newest [unreadRunLimit] visible messages past [UnreadRunKey.lastReadSeq], oldest first.
final unreadRunProvider = StreamProvider.autoDispose
    .family<UnreadRun, UnreadRunKey>((ref, key) async* {
      final store = await ref.watch(storeProvider.future);
      final blockedIds = ref.watch(blocksProvider.select((s) => s.ids));
      final reposts = ref.watch(blockedRepostIdsProvider).ids;
      yield* store.watchChannel(key.channelId).map((messages) {
        final unread = [
          for (final m in messages)
            if (m.seq > key.lastReadSeq) m,
        ];
        final visible = [
          for (final m in unread)
            if (!hiddenByBlock(m, blockedIds, reposts)) m,
        ];
        return UnreadRun(
          messages: visible.length <= unreadRunLimit
              ? visible
              : visible.sublist(visible.length - unreadRunLimit),
          blocked: unread.length - visible.length,
        );
      });
    });

/// Unread runs kept loaded after scrolling away, so scrolling back refetches nothing.
final _recentRuns = KeepAliveCache(24);

/// Pages fetched for one run at most, so a channel full of hidden re-posts cannot loop.
const _maxExtrasPages = 8;

/// Loads the shown run's attachments and re-post marks into the extras, which the local store does not keep.
///
/// Pages back from the newest message until every shown row has extras, and pins what it applies so the retention sweep keeps it.
final unreadExtrasProvider = FutureProvider.autoDispose
    .family<void, UnreadRunKey>((ref, key) async {
      final extras = ref.read(messageExtrasProvider.notifier);
      final api = ref.watch(apiProvider);
      final pinned = <String>[];
      var held = false;
      ref.onDispose(() => extras.unpin(pinned));
      int? before;
      try {
        for (var i = 0; i < _maxExtrasPages; i++) {
          final run = (await ref.read(unreadRunProvider(key).future)).messages;
          final known = ref.read(messageExtrasProvider);
          // A live update alone does not name whom a re-post is of.
          if (run.every((m) => known[m.id]?.fromMessage ?? false)) return;
          if (!held) {
            _recentRuns.hold(ref, key);
            held = true;
          }
          final page = await api.listMessagePage(
            key.channelId,
            before: before,
            limit: unreadRunLimit,
          );
          extras
            ..applyMessages(page.messages)
            ..pin(page.messages.map((m) => m.id));
          pinned.addAll(page.messages.map((m) => m.id));
          final oldest = page.minRawSeq;
          if (page.isShort(unreadRunLimit) ||
              oldest == null ||
              oldest <= key.lastReadSeq) {
            return;
          }
          before = oldest;
        }
      } on Object catch (error, stack) {
        _recentRuns.release(key);
        AppLog.swallowed(
          LogTag.ui,
          'Could not load the attachments of an unread run',
          error,
          stack,
        );
      }
    });
