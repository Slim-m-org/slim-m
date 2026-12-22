// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Re-files saved accounts whose server changed address but is the same server.
library;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_platform/platform.dart';

import '../../../providers/space_scoped_preferences.dart';
import '../../auth/providers/server_identity_proof.dart'
    show identityHandleFor, identityProofHandleFor;
import 'account.dart';

/// Old origin to new address for servers this project moved: the same data and
/// accounts, so a saved sign-in keeps working under the new name.
final Map<String, Uri> movedServers = {
  'https://official.npc-server.top': Uri.parse('https://slim-m.space'),
  'https://slim-review.npc-server.top': Uri.parse(
    'https://review.slim-m.space',
  ),
  'https://slim-beta.npc-server.top': Uri.parse('https://beta.slim-m.space'),
};

/// Moves every account in [index] filed under a [moves] key to its new address,
/// keeping its database file, session and pinned server identity.
///
/// The new session is written before the index names it and the old one is
/// deleted only after, so a launch that dies midway still has a usable sign-in.
/// An account already saved under the new address wins, and the old entry goes.
Future<AccountIndex> applyServerMoves(
  AccountIndex index,
  KeyStore keys,
  Future<void> Function(AccountIndex) save, {
  Map<String, Uri>? moves,
}) async {
  final table = moves ?? movedServers;
  final moving = [
    for (final a in index.accounts)
      if (table.containsKey(a.origin)) a,
  ];
  if (moving.isEmpty) return index;

  var next = index;
  final staleSessions = <String>[];
  for (final old in moving) {
    final target = table[old.origin]!;
    final moved = Account(
      origin: originOf(target),
      serverUrl: target,
      dbFile: old.dbFile,
    );
    if (next.byOrigin(moved.origin) == null) {
      final session = await keys.read(old.sessionHandle);
      if (session != null) await keys.put(moved.sessionHandle, session);
      await _copyIdentity(keys, old.serverUrl, target);
      next = _replace(next, old, moved);
    } else {
      next = next.without(old.origin);
    }
    staleSessions.add(old.sessionHandle);
  }
  await save(next);
  for (final handle in staleSessions) {
    await keys.delete(handle);
  }
  return next;
}

AccountIndex _replace(AccountIndex index, Account old, Account moved) =>
    AccountIndex(
      accounts: [for (final a in index.accounts) a == old ? moved : a],
      activeOrigin: index.activeOrigin == old.origin
          ? moved.origin
          : index.activeOrigin,
    );

Future<void> _copyIdentity(KeyStore keys, Uri from, Uri to) async {
  final pinned = await keys.read(identityHandleFor(from));
  if (pinned != null && await keys.read(identityHandleFor(to)) == null) {
    await keys.put(identityHandleFor(to), pinned);
  }
  final proof = await keys.read(identityProofHandleFor(from));
  if (proof != null && await keys.read(identityProofHandleFor(to)) == null) {
    await keys.put(identityProofHandleFor(to), proof);
  }
}

String _carriedMarker(String origin) => 'slimm.space_moves_carried.$origin';

/// Gives each moved server's new address the per-Space settings kept under its old one, once, before they are read.
///
/// Done at every launch rather than with the index move, because installs that moved earlier still hold the old keys. A value the new address already has, or removed, wins.
Future<void> carryMovedSpacePreferences(
  SharedPreferences prefs, {
  Map<String, Uri>? moves,
}) async {
  for (final entry in (moves ?? movedServers).entries) {
    final to = originOf(entry.value);
    if (prefs.containsKey(_carriedMarker(to))) continue;
    for (final key in spaceScopedKeys) {
      await _carry(
        prefs,
        spaceScopedKey(entry.key, key),
        spaceScopedKey(to, key),
      );
    }
    await prefs.setBool(_carriedMarker(to), true);
  }
}

Future<void> _carry(SharedPreferences prefs, String from, String to) async {
  if (prefs.containsKey(to) || prefs.containsKey('$to.removed')) return;
  switch (prefs.get(from)) {
    case final bool value:
      await prefs.setBool(to, value);
    case final int value:
      await prefs.setInt(to, value);
    case final double value:
      await prefs.setDouble(to, value);
    case final String value:
      await prefs.setString(to, value);
    case final List<Object?> value:
      await prefs.setStringList(to, value.cast<String>());
    case null:
      if (prefs.containsKey('$from.removed')) {
        await prefs.setBool('$to.removed', true);
      }
  }
}
