// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The upload sessions this client opened and has neither finished nor
/// discarded, kept where the next run finds them, so a quit or a crash
/// mid-upload does not leave a session holding a slot on the server.
library;

import 'dart:async';

import 'logging/app_log.dart';
import 'uuid_v7.dart';

/// Where the ledger keeps its ids between runs; the app backs it with its
/// preferences. Without one the ledger lives only as long as the process.
abstract interface class UploadSessionStore {
  Future<List<String>> read();
  Future<void> write(List<String> ids);
}

class _InMemory implements UploadSessionStore {
  List<String> _ids = const [];

  @override
  Future<List<String>> read() async => _ids;

  @override
  Future<void> write(List<String> ids) async => _ids = List.of(ids);
}

/// The server drops an unfinished session a day after it opened; an id older
/// than this is gone already and needs no discard.
const _serverKeepsSessions = Duration(hours: 25);

class UploadSessionLedger {
  UploadSessionLedger({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;
  UploadSessionStore _store = _InMemory();
  final Set<String> _thisRun = {};
  Future<void> _writes = Future.value();

  /// Keeps the ledger in [store] from now on, carrying over this run's ids.
  void persistIn(UploadSessionStore store) {
    final carried = Set.of(_thisRun);
    _store = store;
    if (carried.isNotEmpty) _update((ids) => {...ids, ...carried}.toList());
  }

  /// Notes session [id] before its create goes out: a create whose answer is
  /// lost may still have opened it.
  void opened(String id) {
    _thisRun.add(id);
    _update((ids) => [...ids.where((kept) => kept != id), id]);
  }

  /// Forgets session [id] once it completed or the server confirmed it gone.
  void closed(String id) {
    _thisRun.remove(id);
    _update((ids) => ids.where((kept) => kept != id).toList());
  }

  /// The sessions this run opened and has not yet finished or discarded.
  List<String> get openThisRun => List.unmodifiable(_thisRun);

  /// The sessions an earlier run left open: never one this run opened, and
  /// none the server has dropped on its own by now.
  Future<List<String>> leftovers() async {
    await _writes;
    final ids = await _store.read();
    return ids.where((id) => !_thisRun.contains(id) && _live(id)).toList();
  }

  bool _live(String id) {
    final minted = uuidV7Millis(id);
    if (minted == null) return false;
    final age = _now().millisecondsSinceEpoch - minted;
    return age < _serverKeepsSessions.inMilliseconds;
  }

  void _update(List<String> Function(List<String> ids) change) {
    final store = _store;
    _writes = _writes.then((_) async {
      final ids = (await store.read()).where(_live).toList();
      await store.write(change(ids));
    }).catchError((Object error, StackTrace stack) {
      AppLog.swallowed(LogTag.net,
          'Could not note an upload session for the next run', error, stack);
    });
  }
}
