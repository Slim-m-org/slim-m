// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The channels a `#name` can point at: what this reader's store holds, which
/// is only what they can see, so nothing built on it can name a hidden one.
library;

import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_data/data.dart';

import '../../../providers/providers.dart';

typedef LinkableChannel = ({
  String id,
  String name,
  String kind,
  bool restricted,
  String? categoryId,
});

/// Deduped to these fields, since the table is written on every message.
final _channelRowsProvider = StreamProvider.autoDispose<List<LinkableChannel>>((
  ref,
) {
  final store = ref.watch(storeProvider).valueOrNull;
  if (store == null) return const Stream.empty();
  return store
      .watchChannels()
      .map(
        (rows) => [
          for (final c in rows)
            if (c.kind != 'dm')
              (
                id: c.id,
                name: c.name,
                kind: c.kind,
                restricted: c.restricted ?? false,
                categoryId: c.categoryId,
              ),
        ],
      )
      .distinct(listEquals);
});

final _categoryNamesProvider = StreamProvider.autoDispose<Map<String, String>>((
  ref,
) {
  final store = ref.watch(storeProvider).valueOrNull;
  if (store == null) return const Stream.empty();
  return store
      .watchCategories()
      .map((rows) => {for (final c in rows) c.id: c.name})
      .distinct(mapEquals);
});

/// By position, not grouped by category as the rail draws them; never a DM.
final linkableChannelsProvider = Provider.autoDispose<List<LinkableChannel>>(
  (ref) => ref.watch(_channelRowsProvider).valueOrNull ?? const [],
);

/// Category id to name, the second line that tells two same-named channels apart.
final channelCategoryNamesProvider = Provider.autoDispose<Map<String, String>>(
  (ref) => ref.watch(_categoryNamesProvider).valueOrNull ?? const {},
);

/// Channel id to name, for a one-line preview.
final channelNamesProvider = Provider.autoDispose<Map<String, String>>(
  (ref) => {for (final c in ref.watch(linkableChannelsProvider)) c.id: c.name},
);

/// [channelNamesProvider] for a preview of [content], watched only when it
/// links a channel: most rows of a list do not, and need no subscription.
Map<String, String> watchChannelNames(WidgetRef ref, String content) =>
    content.contains('<#') ? ref.watch(channelNamesProvider) : const {};

/// Lower-cased name to the id last picked for it, so a restored draft keeps
/// meaning the channel that was picked when two share a name.
final channelPickMemoryProvider = Provider<Map<String, String>>((ref) => {});
