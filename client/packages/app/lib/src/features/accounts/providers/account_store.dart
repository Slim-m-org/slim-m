// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reads and writes the account index, and moves a pre-accounts install's
/// single session into it. See docs/decisions/0068-multiple-servers-in-one-app.md.
library;

import 'dart:convert';

import 'package:slimm_platform/platform.dart';

import '../../../providers/providers.dart'
    show serverUrlHandle, sessionTokenHandle;
import 'account.dart';
import 'account_server_moves.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag;

/// The key-store entry holding the [AccountIndex]. It carries no secrets.
const accountIndexHandle = 'slimm.accounts';

/// The cross-tab lock every write of the index runs under.
const accountIndexLock = 'slimm-account-index';

class AccountStore {
  AccountStore(this._keys);

  final KeyStore _keys;

  /// The saved index, or an empty one when nothing usable is stored.
  ///
  /// Never deletes: an unreadable index is left for the next launch to retry.
  Future<AccountIndex> load() async {
    final raw = await _keys.read(accountIndexHandle);
    if (raw == null) return const AccountIndex();
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final accounts = <Account>[
        for (final row in (json['accounts'] as List? ?? const []))
          ?Account.tryFromJson(row),
      ];
      return AccountIndex(
        accounts: accounts,
        activeOrigin: json['active'] as String?,
      );
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not read the saved account list; starting with none',
        error,
        stack,
      );
      return const AccountIndex();
    }
  }

  /// Every database file the saved index names, or null when that cannot be said for certain.
  ///
  /// Stricter than [load], which carries on without an entry it cannot use: a file is deleted for not being in this answer.
  Future<Set<String>?> namedDatabases() async {
    try {
      final raw = await _keys.read(accountIndexHandle);
      if (raw == null) return null;
      final rows = (jsonDecode(raw) as Map<String, dynamic>)['accounts'];
      final files = <String>{};
      for (final row in rows as List<dynamic>) {
        final file = (row as Map<String, dynamic>)['dbFile'] as String;
        if (file.isEmpty) return null;
        files.add(file);
      }
      return files;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not read the saved account list; no database is deleted',
        error,
        stack,
      );
      return null;
    }
  }

  Future<void> save(AccountIndex index) =>
      _keys.put(accountIndexHandle, jsonEncode(index.toJson()));

  Future<String?> readSession(Account account) =>
      _keys.read(account.sessionHandle);

  /// Whether any tab holds a sign-in for [account]; unknown counts as yes, as dropping it deletes its database.
  Future<bool> mayHoldSession(Account account) async {
    try {
      return await readSession(account) != null;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not check for a saved sign-in; keeping the account',
        error,
        stack,
      );
      return true;
    }
  }

  Future<void> writeSession(Account account, String tokenJson) =>
      _keys.put(account.sessionHandle, tokenJson);

  Future<void> deleteSession(Account account) =>
      _keys.delete(account.sessionHandle);

  /// Adopts the legacy `server_url` / `session_token_pair` pair as the first
  /// account when no index exists yet; otherwise returns the saved index, with
  /// any account on a [movedServers] address re-filed under its new one.
  ///
  /// The legacy handles are removed only after the new entries read back, so
  /// a launch that dies midway runs this again instead of losing the session.
  Future<AccountIndex> loadOrMigrate() async {
    final saved = await load();
    if (saved.accounts.isNotEmpty) return applyServerMoves(saved, _keys, save);

    final legacyUrl = await _keys.read(serverUrlHandle);
    final server = legacyUrl == null ? null : Uri.tryParse(legacyUrl);
    if (server == null || !server.hasScheme || server.host.isEmpty) {
      return saved;
    }
    final account = Account.forServer(server, dbFile: legacyDatabaseFile);
    final legacySession = await _keys.read(sessionTokenHandle);
    if (legacySession != null) {
      await writeSession(account, legacySession);
    }
    final index = AccountIndex(
      accounts: [account],
      activeOrigin: account.origin,
    );
    await save(index);

    if (await _landed(account, legacySession)) {
      await _keys.delete(sessionTokenHandle);
      await _keys.delete(serverUrlHandle);
    }
    return index;
  }

  /// Whether the new entries read back, so the legacy ones are safe to drop.
  Future<bool> _landed(Account account, String? legacySession) async {
    try {
      if ((await load()).byOrigin(account.origin) == null) return false;
      return legacySession == null ||
          await _keys.read(account.sessionHandle) == legacySession;
    } catch (error, stack) {
      AppLog.swallowed(
        LogTag.auth,
        'Could not confirm the saved sign-in was stored',
        error,
        stack,
      );
      return false;
    }
  }
}
