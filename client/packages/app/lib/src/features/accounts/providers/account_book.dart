// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The list of accounts on this device as [AccountHost] holds it: reading it,
/// writing each change back, and dropping the database of an account that left.
library;

import 'dart:async';

import 'package:slimm_api/api.dart' show LogTag, reportFailure;
import 'package:slimm_platform/platform.dart' show CrossTab;

import 'account.dart';
import 'account_databases.dart';
import 'account_index_writer.dart';
import 'account_store.dart';

class AccountBook {
  AccountBook({
    required this.store,
    required this.openFiles,
    required this.newDbFile,
    CrossTab? crossTab,
    this.databases,
  }) : _writer = AccountIndexWriter(store, crossTab);

  final AccountStore store;

  /// The database files containers are reading right now.
  final Iterable<String> Function() openFiles;
  final String Function() newDbFile;

  /// Deletes the databases of accounts that are gone; null leaves them on disk.
  final AccountDatabases? databases;
  final AccountIndexWriter _writer;

  AccountIndex get index => _index;
  AccountIndex _index = const AccountIndex();

  /// Whether the saved list could not be read yet.
  bool get unread => _writer.unread;

  /// Every account filed on this device; null while the list could not be read.
  List<Account>? get filed => unread ? null : _index.accounts;

  /// The launch read; a failure leaves the list [unread].
  Future<void> load() async {
    try {
      _index = await store.loadOrMigrate();
    } catch (error, stack) {
      _reportUnread(error, stack);
      _index = const AccountIndex();
      _writer.unread = true;
    }
  }

  /// Reads an [unread] list again. False when it still cannot be read, or an account was filed meanwhile.
  Future<bool> reload() async {
    final AccountIndex read;
    try {
      read = await store.loadOrMigrate();
    } catch (error, stack) {
      _reportUnread(error, stack);
      return false;
    }
    if (_index.accounts.isNotEmpty) return false;
    _index = read;
    _writer.unread = false;
    return true;
  }

  void _reportUnread(Object error, StackTrace stack) =>
      reportFailure(LogTag.auth, 'read the saved accounts', error, stack);

  Future<void> _save(
    FutureOr<AccountIndex> Function(AccountIndex stored) change,
  ) => _writer.save(change, known: _index);

  /// The files an account here is filed under or a container reads, whatever the saved list says.
  Set<String> _filesInUse() => {
    for (final account in _index.accounts) account.dbFile,
    ...openFiles(),
  };

  void forgetDatabase(String file) =>
      unawaited(databases?.forget(file, _filesInUse) ?? Future.value());

  void sweepDatabases() {
    if (!unread) databases?.sweepLater(_filesInUse);
  }

  /// Remembers [account] as the one in front.
  ///
  /// A sign-in files the account again, in case another tab dropped it as unused meanwhile.
  void persistActive(Account account, {bool signedIn = false}) {
    final origin = account.origin;
    _index = _index.withActive(origin);
    unawaited(
      _save((index) {
        final filed = !signedIn || index.byOrigin(origin) != null;
        return (filed ? index : index.withAccount(account)).withActive(origin);
      }),
    );
  }

  /// Files the account of a chosen [server], taking [dropped] out of the list.
  /// [existed] when that server was filed already. Not written until [saveChosen].
  ({Account account, bool existed}) choose(Uri server, {Account? dropped}) {
    final existing = _index.byOrigin(originOf(server));
    if (dropped != null) _index = _index.without(dropped.origin);
    final account =
        existing ??
        Account.forServer(server, dbFile: _index.unusedDatabaseFile(newDbFile));
    _index = _index.withAccount(account);
    return (account: account, existed: existing != null);
  }

  /// Writes what [choose] filed. [stored] is another tab's entry for the same server, which wins;
  /// [keptDropped] when the dropped account may still hold a session, so it stays in the saved list.
  Future<({Account? stored, bool keptDropped})> saveChosen(
    Account account, {
    Account? dropped,
  }) async {
    Account? stored;
    var kept = false;
    await _save((index) async {
      kept = dropped != null && await store.mayHoldSession(dropped);
      final base = dropped != null && !kept
          ? index.without(dropped.origin)
          : index;
      stored = base.byOrigin(account.origin);
      return stored == null ? base.withAccount(account) : base;
    });
    return (stored: stored, keptDropped: kept);
  }

  /// Takes up another tab's entry for a server over this one's.
  void adopt(Account account) => _index = _index.withAccount(account);

  /// Puts back a dropped account that stays filed, or deletes its database.
  void settleDropped(Account dropped, {required bool kept}) {
    if (kept) {
      _index = _index.withAccount(dropped);
    } else {
      forgetDatabase(dropped.dbFile);
    }
  }

  /// Takes [account] out of the list unless it may hold a session; true when it stays.
  Future<bool> discardUnused(Account account) async {
    var kept = false;
    await _save((index) async {
      kept = await store.mayHoldSession(account);
      return kept ? index : index.without(account.origin);
    });
    if (!kept) _index = _index.without(account.origin);
    return kept;
  }

  /// Takes [origin] out of the list at once; the future is the write.
  Future<void> remove(String origin) {
    _index = _index.without(origin);
    return _save((index) => index.without(origin));
  }

  void dispose() => databases?.dispose();
}
