// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The caller's own saved messages: the stored copy at once, then the server's.
///
/// What a person may still see is the server's judgement, so its answer replaces
/// the copy whole and the copy is only ever shown until, or instead of, that answer.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show MessageStoreSaved;

import '../../../providers/providers.dart';

/// [offline] is true when the server could not be asked, so [entries] are the stored copy.
typedef SavedList = ({List<api.SavedMessage> entries, bool offline});

/// Reloads on every watch, which is once per sheet open: `autoDispose` drops it
/// as soon as the sheet closes.
final savedMessagesProvider = StreamProvider.autoDispose<SavedList>((
  ref,
) async* {
  final client = ref.watch(apiProvider);
  final store = await ref.watch(storeProvider.future);
  final kept = _read(await store.savedCopies());
  if (kept.isNotEmpty) yield (entries: kept, offline: false);
  try {
    final json = await client.savedMessagesJson();
    await store.replaceSavedCopies([
      for (final entry in json) entry as Map<String, dynamic>,
    ]);
    yield (entries: _read(json), offline: false);
  } on api.TransportException {
    if (kept.isEmpty) rethrow;
    yield (entries: kept, offline: true);
  } on api.UnavailableException {
    if (kept.isEmpty) rethrow;
    yield (entries: kept, offline: true);
  }
});

List<api.SavedMessage> _read(List<dynamic> json) => [
  for (final entry in json)
    api.SavedMessage.fromJson(entry as Map<String, dynamic>),
];
