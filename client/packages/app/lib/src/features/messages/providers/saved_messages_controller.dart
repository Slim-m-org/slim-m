// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The caller's own saved messages: the stored copy at once, then the server's.
///
/// What a person may still see is the server's judgement, so its answer replaces
/// the copy whole and the copy is only ever shown until, or instead of, that answer.
library;

import 'dart:async';
import 'dart:math';

import 'package:clock/clock.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_data/data.dart' show MessageStore, MessageStoreSaved;

import '../../../providers/providers.dart';
import '../../../providers/session_scope.dart';
import '../../../providers/sync_controller.dart';
import '../../../sync/providers/shown_sync_status.dart';

/// [offline] is true while the server cannot be asked, so [entries] are the stored copy.
typedef SavedList = ({List<api.SavedMessage> entries, bool offline});

/// Reloads on every watch, which is once per sheet open: `autoDispose` drops it
/// as soon as the sheet closes.
final savedMessagesProvider = StreamProvider.autoDispose<SavedList>((
  ref,
) async* {
  followSession(ref);
  final ask = _SavedAsk(ref);
  final silent = ref.watch(saysOfflineProvider);
  final store = await ref.watch(storeProvider.future);
  final kept = _read(await store.savedCopies(owner: ask.owner));
  if (kept.isNotEmpty) yield (entries: kept, offline: silent);
  try {
    yield (entries: _read(await ask.fetch(store)), offline: false);
  } on api.TransportException {
    if (kept.isEmpty) rethrow;
    yield (entries: kept, offline: true);
  } on api.UnavailableException {
    if (kept.isEmpty) rethrow;
    yield (entries: kept, offline: true);
  }
});

/// Skips an entry this build cannot read, as [api.SlimmApi.listSavedMessages] does.
List<api.SavedMessage> _read(List<dynamic> json) =>
    api.readEach(json, api.SavedMessage.fromJson);

/// One reading of the list, for the person signed in when it was made.
class _SavedAsk {
  _SavedAsk(Ref ref)
    : owner = ref.read(sessionProvider).tokens?.userId,
      _client = ref.read(apiProvider),
      _isSame = sameSessionCheck(ref);

  final String? owner;
  final api.SlimmApi _client;
  final bool Function() _isSame;

  /// Asks the server and keeps its answer, unless that person has left since:
  /// their copy was emptied then, and must stay so.
  Future<List<dynamic>> fetch(MessageStore store) async {
    final json = await _client.savedMessagesJson();
    if (_isSame()) {
      await store.replaceSavedCopies([
        for (final entry in json)
          if (entry case final Map<String, dynamic> saved) saved,
      ], owner: owner);
    }
    return json;
  }
}

/// The quiet read waits this long and up to [savedCopySpread] more after going
/// live, so the apps a server restart brings back do not all ask at once.
const savedCopyRest = Duration(seconds: 3);
const savedCopySpread = Duration(seconds: 20);

/// How old the copy may get in an app that is never closed.
const savedCopyMaxAge = Duration(days: 1);

/// Keeps the saved list readable offline for somebody who has not opened it here:
/// read once after the session goes live, then only when it changed on this
/// device or is older than [savedCopyMaxAge]. A reconnect alone reads nothing.
final savedCopyKeeperProvider = NotifierProvider<SavedCopyKeeper, void>(
  SavedCopyKeeper.new,
);

class SavedCopyKeeper extends Notifier<void> {
  Timer? _timer;
  DateTime? _readAt;

  @override
  void build() {
    followSession(ref);
    _readAt = null;
    ref.listen(syncResyncProvider, (_, _) => _plan());
    ref.onDispose(() => _timer?.cancel());
  }

  /// The person saved something here, so the copy is behind.
  void changed() {
    _readAt = null;
    if (ref.read(syncControllerProvider) == SyncStatus.live) _plan();
  }

  void _plan() {
    final readAt = _readAt;
    if (readAt != null && clock.now().difference(readAt) < savedCopyMaxAge) {
      return;
    }
    _timer?.cancel();
    final spread = Random().nextInt(savedCopySpread.inMilliseconds);
    _timer = Timer(
      savedCopyRest + Duration(milliseconds: spread),
      () => unawaited(_readNow()),
    );
  }

  Future<void> _readNow() async {
    if (!ref.read(sessionProvider).isSignedIn ||
        ref.read(syncControllerProvider) != SyncStatus.live) {
      return;
    }
    final asked = _readAt = clock.now();
    try {
      final ask = _SavedAsk(ref);
      await ask.fetch(await ref.read(storeProvider.future));
    } on Object catch (error, stack) {
      if (_readAt == asked) _readAt = null;
      api.AppLog.swallowed(
        api.LogTag.sync,
        'Could not keep a copy of the saved messages',
        error,
        stack,
      );
    }
  }
}
