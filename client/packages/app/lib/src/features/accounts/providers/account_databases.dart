// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Deletes the local databases of accounts that are gone.
///
/// A live account's database holds drafts and unsent messages no server has, so
/// anything uncertain here leaves the file where it is.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show AppLog, LogTag;
import 'package:slimm_data/data.dart';
import 'package:slimm_platform/platform.dart' show CrossTab;

import 'account_store.dart';

/// Past the launch, whose accounts are opening their own databases meanwhile.
const _sweepAfter = Duration(minutes: 1);

/// Filing an account waits on the same lock, so no step under it may take longer.
const _stepUnderLock = Duration(seconds: 5);

class AccountDatabases {
  AccountDatabases({
    required AccountStore store,
    CrossTab? crossTab,
    Future<List<String>> Function() generated = generatedDatabaseFiles,
    Future<void> Function(String file) delete = _delete,
  }) : _store = store,
       _crossTab = crossTab,
       _generated = generated,
       _deleteFile = delete;

  final AccountStore _store;
  final CrossTab? _crossTab;
  final Future<List<String>> Function() _generated;
  final Future<void> Function(String file) _deleteFile;
  Timer? _sweep;

  /// Deletes [file] once everything here has closed it, unless the saved list or [inUse] still names it.
  Future<void> forget(String file, Set<String> Function() inUse) async {
    await databaseReleased(file);
    await _deleteUnnamed(file, inUse, needsAccounts: false);
  }

  /// Sweeps once, a while from now.
  void sweepLater(Set<String> Function() inUse) =>
      _sweep = Timer(_sweepAfter, () => unawaited(sweep(inUse)));

  /// Deletes the generated databases an earlier run left that no account is filed under.
  Future<void> sweep(Set<String> Function() inUse) async {
    try {
      for (final file in await _generated()) {
        await _deleteUnnamed(file, inUse, needsAccounts: true);
      }
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        'Could not look for databases left by removed accounts',
        error,
        stack,
      );
    }
  }

  /// [needsAccounts] also asks for a list with somebody in it: an empty one may be a list that was lost.
  Future<void> _deleteUnnamed(
    String file,
    Set<String> Function() inUse, {
    required bool needsAccounts,
  }) async {
    Future<void> body() async {
      final named = await _store.namedDatabases().timeout(_stepUnderLock);
      if (named == null || (needsAccounts && named.isEmpty)) return;
      if (named.contains(file) || inUse().contains(file)) return;
      await _deleteFile(file).timeout(_stepUnderLock);
    }

    try {
      // Under the lock no other tab can be filing an account while the list is read.
      final tabs = _crossTab;
      await (tabs == null ? body() : tabs.exclusive(accountIndexLock, body));
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.data,
        "A removed account's database stays for now",
        error,
        stack,
      );
    }
  }

  void dispose() => _sweep?.cancel();
}

Future<void> _delete(String file) => deleteSlimmDatabase(fileName: file);
