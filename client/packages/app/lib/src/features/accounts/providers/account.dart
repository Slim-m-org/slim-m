// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One signed-in server: the identity of an account and where its data lives.
/// See docs/decisions/0068-multiple-servers-in-one-app.md.
library;

import '../../../ids.dart';

/// The database file the pre-accounts install already used, kept by the
/// account that migrates from it so no cache is copied or lost.
const legacyDatabaseFile = 'slimm.sqlite';

/// What a container with no account yet opens, so it never reads or clears the file of one that has.
const unfiledDatabaseFile = 'slimm-unfiled.sqlite';

/// `scheme://host[:port]`, lowercased: the one key an account is filed under.
String originOf(Uri server) {
  final port = server.hasPort ? ':${server.port}' : '';
  return '${server.scheme}://${server.host}$port'.toLowerCase();
}

/// The key-store handle an account's session is stored under.
String sessionHandleFor(String origin) => 'session:$origin';

/// A fresh, filesystem-safe database name for a newly added account.
///
/// Random rather than derived from the origin, so no two servers can be made to share a file.
String newDatabaseFile() => 'slimm-${newAccountDatabaseId()}.sqlite';

class Account {
  const Account({
    required this.origin,
    required this.serverUrl,
    required this.dbFile,
  });

  factory Account.forServer(Uri server, {String? dbFile}) {
    final origin = originOf(server);
    return Account(
      origin: origin,
      serverUrl: server,
      dbFile: dbFile ?? newDatabaseFile(),
    );
  }

  /// Null for an entry that cannot be used, so one bad row never drops the rest.
  static Account? tryFromJson(Object? json) {
    if (json is! Map) return null;
    final url = Uri.tryParse('${json['serverUrl']}');
    final dbFile = json['dbFile'];
    if (url == null || !url.hasScheme || url.host.isEmpty) return null;
    if (dbFile is! String || dbFile.isEmpty) return null;
    return Account(origin: originOf(url), serverUrl: url, dbFile: dbFile);
  }

  final String origin;
  final Uri serverUrl;
  final String dbFile;

  String get sessionHandle => sessionHandleFor(origin);

  Map<String, Object?> toJson() => {
    'origin': origin,
    'serverUrl': serverUrl.toString(),
    'dbFile': dbFile,
  };

  @override
  bool operator ==(Object other) =>
      other is Account && other.origin == origin && other.dbFile == dbFile;

  @override
  int get hashCode => Object.hash(origin, dbFile);
}

/// The persisted list of accounts and which one was in front.
class AccountIndex {
  const AccountIndex({this.accounts = const [], this.activeOrigin});

  final List<Account> accounts;
  final String? activeOrigin;

  Account? get active {
    for (final account in accounts) {
      if (account.origin == activeOrigin) return account;
    }
    return accounts.isEmpty ? null : accounts.first;
  }

  Account? byOrigin(String origin) {
    for (final account in accounts) {
      if (account.origin == origin) return account;
    }
    return null;
  }

  /// A name from [make] that no account here already caches into.
  String unusedDatabaseFile(String Function() make) {
    for (var attempt = 0; attempt < 8; attempt++) {
      final file = make();
      if (file == legacyDatabaseFile) continue;
      if (accounts.every((a) => a.dbFile != file)) return file;
    }
    throw StateError('Could not find an unused database file name');
  }

  AccountIndex withAccount(Account account) => AccountIndex(
    accounts: [
      for (final a in accounts)
        if (a.origin != account.origin) a,
      account,
    ],
    activeOrigin: activeOrigin,
  );

  AccountIndex without(String origin) => AccountIndex(
    accounts: [
      for (final a in accounts)
        if (a.origin != origin) a,
    ],
    activeOrigin: activeOrigin == origin ? null : activeOrigin,
  );

  AccountIndex withActive(String? origin) =>
      AccountIndex(accounts: accounts, activeOrigin: origin);

  Map<String, Object?> toJson() => {
    'active': activeOrigin,
    'accounts': [for (final a in accounts) a.toJson()],
  };
}
