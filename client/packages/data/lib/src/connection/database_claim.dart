// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Which browser tabs may have one local database open at the same time.
///
/// Tabs share it through one worker, which only works while they run the same
/// worker file and the same schema: a second worker writes over the first, and
/// drift never migrates a database that is already open. Each tab therefore
/// holds a lock naming both for as long as it has the database open.
library;

import 'package:slimm_api/api.dart' show tabClaimsDatabaseLock, tabOpenLock;

import 'database_key.dart';

/// A lock some tab holds now.
typedef HeldLock = ({String name, String tab});

/// Lets go of a claim; completes once the browser has the lock back.
typedef ReleaseClaim = Future<void> Function();

/// The slice of the browser's lock manager a database claim needs.
abstract interface class DatabaseLocks {
  Future<List<HeldLock>> held();

  /// Holds [name] in shared mode until released, or until the tab closes.
  Future<ReleaseClaim> hold(String name);

  /// Runs [body] while no other tab runs one under the same [name].
  Future<T> exclusive<T>(String name, Future<T> Function() body);
}

class DatabaseClaims {
  const DatabaseClaims(
    this._locks,
    this.database, {
    required this.version,
    required this.shareable,
  });

  final DatabaseLocks _locks;
  final String database;

  /// What two tabs must have in common to share the database.
  final String version;

  /// False for a tab whose worker is its own, because the browser has no shared
  /// workers or this one would not start; only one tab may then have the database.
  final bool shareable;

  String get _mine => '$_prefix$version${shareable ? '' : '.alone'}';
  String get _prefix => 'slimm-database:$database:';
  String get _gate => 'slimm-database-gate:$database';

  /// Claims the database for this tab, or throws [DatabaseInUseByOtherTab].
  Future<ReleaseClaim> claim() => _locks.exclusive(_gate, () async {
        final held = await _locks.held();
        final others = _claims(held).where((n) => !shareable || n != _mine);
        if (others.isNotEmpty) {
          throw DatabaseInUseByOtherTab('$_mine meets ${others.join(', ')}');
        }
        if (_openInAnUnclaimingTab(held)) {
          throw const DatabaseInUseByOtherTab('a tab makes no claims');
        }
        return _locks.hold(_mine);
      });

  /// Runs [body] while no tab has the database, this one included, and none
  /// can open it; throws [DatabaseInUseByOtherTab] when one has.
  Future<T> whileUnclaimed<T>(Future<T> Function() body) =>
      _locks.exclusive(_gate, () async {
        final held = await _locks.held();
        if (_claims(held).isNotEmpty || _openInAnUnclaimingTab(held)) {
          throw const DatabaseInUseByOtherTab('still open, so not cleared');
        }
        return body();
      });

  Iterable<String> _claims(List<HeldLock> held) =>
      held.map((lock) => lock.name).where((name) => name.startsWith(_prefix));

  /// A tab from before claims existed; it may have any database open.
  bool _openInAnUnclaimingTab(List<HeldLock> held) {
    Set<String> tabsWith(String name) => {
          for (final lock in held)
            if (lock.name == name) lock.tab
        };
    return tabsWith(tabOpenLock)
        .difference(tabsWith(tabClaimsDatabaseLock))
        .isNotEmpty;
  }
}
