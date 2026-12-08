// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The messages a channel got since the reader last read it, for the Unreads view.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';

import '../../../providers/providers.dart';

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
