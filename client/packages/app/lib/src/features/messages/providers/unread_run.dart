// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The messages a channel got since the reader last read it, for the Unreads view.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag, SlimmApiMessages;
import 'package:slimm_data/data.dart';

import '../../../providers/cache_for.dart';
import '../../../providers/providers.dart';
import 'message_extras.dart';

/// Newest unread messages shown under one channel; the rest are counted, not drawn.
const unreadRunLimit = 12;

/// One channel and the read marker its run is measured from.
typedef UnreadRunKey = ({String channelId, int lastReadSeq});

/// The newest [unreadRunLimit] delivered messages past [UnreadRunKey.lastReadSeq], oldest first.
final unreadRunProvider = StreamProvider.autoDispose
    .family<List<Message>, UnreadRunKey>((ref, key) async* {
      final store = await ref.watch(storeProvider.future);
      yield* store.watchChannel(key.channelId).map((messages) {
        final unread = [
          for (final m in messages)
            if (m.seq > key.lastReadSeq) m,
        ];
        return unread.length <= unreadRunLimit
            ? unread
            : unread.sublist(unread.length - unreadRunLimit);
      });
    });

/// Unread runs kept loaded after scrolling away, so scrolling back refetches nothing.
final _recentRuns = KeepAliveCache(24);

/// Loads the newest run's attachments into the extras, which the local store does not keep.
///
/// Skips the request when every message in the run already has extras, and pins what it applies so the retention sweep keeps it.
final unreadExtrasProvider = FutureProvider.autoDispose
    .family<void, UnreadRunKey>((ref, key) async {
      final run = ref.read(unreadRunProvider(key)).valueOrNull ?? const [];
      final extras = ref.read(messageExtrasProvider.notifier);
      final known = ref.read(messageExtrasProvider);
      if (run.every((m) => known.containsKey(m.id))) return;
      _recentRuns.hold(ref, key);
      final pinned = <String>[];
      ref.onDispose(() => extras.unpin(pinned));
      try {
        final page = await ref
            .watch(apiProvider)
            .listMessagePage(key.channelId, limit: unreadRunLimit);
        extras
          ..applyMessages(page.messages)
          ..pin(page.messages.map((m) => m.id));
        pinned.addAll(page.messages.map((m) => m.id));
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
