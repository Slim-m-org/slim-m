// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A saved account on a server that changed address keeps working under the new one.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/providers/space_scoped_preferences.dart';
import 'package:slimm_app/src/features/accounts/providers/account_server_moves.dart';
import 'package:slimm_app/src/features/accounts/providers/account.dart';
import 'package:slimm_app/src/features/accounts/providers/account_store.dart';
import 'package:slimm_app/src/features/auth/providers/server_identity_proof.dart';
import 'package:slimm_platform/testing.dart';

const _session =
    '{"user_id":"u1","access_token":"a","refresh_token":"r","access_expires_at":0}';
const _old = 'https://official.npc-server.top';
const _new = 'https://slim-m.space';
const _friends = 'https://slim.npc-server.top';

Future<void> _saveIndex(
  InMemoryKeyStore keys,
  List<Map<String, String>> rows, {
  String? active,
}) => keys.put(
  accountIndexHandle,
  jsonEncode({'active': active, 'accounts': rows}),
);

void main() {
  test('the official account moves to slim-m.space with its session, cache '
      'and pinned identity, and stays the active one', () async {
    final keys = InMemoryKeyStore();
    await _saveIndex(keys, [
      {'serverUrl': _friends, 'dbFile': 'slimm-friends.sqlite'},
      {'serverUrl': _old, 'dbFile': 'slimm-official.sqlite'},
    ], active: _old);
    await keys.put(sessionHandleFor(_old), _session);
    await keys.put(sessionHandleFor(_friends), 'friends-session');
    await keys.put(identityHandleFor(Uri.parse(_old)), 'pinned-key');

    final index = await AccountStore(keys).loadOrMigrate();

    expect(index.accounts.map((a) => a.origin), [_friends, _new]);
    expect(index.activeOrigin, _new);
    expect(index.byOrigin(_new)!.dbFile, 'slimm-official.sqlite');
    expect(await keys.read(sessionHandleFor(_new)), _session);
    expect(await keys.read(sessionHandleFor(_old)), isNull);
    expect(await keys.read(identityHandleFor(Uri.parse(_new))), 'pinned-key');
    expect(await keys.read(sessionHandleFor(_friends)), 'friends-session');

    final reread = await AccountStore(keys).load();
    expect(reread.byOrigin(_new)?.dbFile, 'slimm-official.sqlite');
    expect(reread.byOrigin(_old), isNull);
  });

  test('an account already re-added at the new address wins over the dead '
      'one', () async {
    final keys = InMemoryKeyStore();
    await _saveIndex(keys, [
      {'serverUrl': _old, 'dbFile': 'slimm-old.sqlite'},
      {'serverUrl': _new, 'dbFile': 'slimm-new.sqlite'},
    ], active: _old);
    await keys.put(sessionHandleFor(_old), 'old-session');
    await keys.put(sessionHandleFor(_new), 'new-session');

    final index = await AccountStore(keys).loadOrMigrate();

    expect(index.accounts.map((a) => a.dbFile), ['slimm-new.sqlite']);
    expect(await keys.read(sessionHandleFor(_new)), 'new-session');
    expect(await keys.read(sessionHandleFor(_old)), isNull);
  });

  test('accounts on servers that did not move are left exactly as they '
      'were', () async {
    final keys = InMemoryKeyStore();
    await _saveIndex(keys, [
      {'serverUrl': _friends, 'dbFile': 'slimm-friends.sqlite'},
    ], active: _friends);
    await keys.put(sessionHandleFor(_friends), _session);
    final before = await keys.read(accountIndexHandle);

    final index = await AccountStore(keys).loadOrMigrate();

    expect(index.accounts.single.origin, _friends);
    expect(await keys.read(accountIndexHandle), before);
    expect(await keys.read(sessionHandleFor(_friends)), _session);
  });

  test('the proof the old address made comes with the pin', () async {
    final keys = InMemoryKeyStore();
    await _saveIndex(keys, [
      {'serverUrl': _old, 'dbFile': 'slimm-official.sqlite'},
    ], active: _old);
    await keys.put(sessionHandleFor(_old), _session);
    await keys.put(identityHandleFor(Uri.parse(_old)), 'pinned-key');
    await keys.put(identityProofHandleFor(Uri.parse(_old)), 'pinned-key');

    await AccountStore(keys).loadOrMigrate();

    expect(
      await keys.read(identityProofHandleFor(Uri.parse(_new))),
      'pinned-key',
    );
  });

  group('settings kept per Space', () {
    final oldKey = spaceScopedKey(
      _old,
      'slimm.notifications.desktop_message_text',
    );
    final newKey = spaceScopedKey(
      _new,
      'slimm.notifications.desktop_message_text',
    );

    Future<SharedPreferences> prefs(Map<String, Object> values) async {
      SharedPreferences.setMockInitialValues(values);
      return SharedPreferences.getInstance();
    }

    test(
      'move to the new address, so a hidden message text stays hidden',
      () async {
        final p = await prefs({
          oldKey: false,
          spaceScopedKey(_old, 'slimm.appearance.time_format'): '24h',
        });

        await carryMovedSpacePreferences(p);

        expect(p.getBool(newKey), isFalse);
        expect(
          p.getString(spaceScopedKey(_new, 'slimm.appearance.time_format')),
          '24h',
        );
      },
    );

    test(
      'a value the new address already has wins, and a removal is carried',
      () async {
        final p = await prefs({
          oldKey: false,
          newKey: true,
          '${spaceScopedKey(_old, 'slimm.voice.hold_music_track')}.removed':
              true,
        });

        await carryMovedSpacePreferences(p);

        expect(p.getBool(newKey), isTrue);
        expect(
          p.getBool(
            '${spaceScopedKey(_new, 'slimm.voice.hold_music_track')}.removed',
          ),
          isTrue,
        );
      },
    );

    test('are carried once, so a later reset is not undone', () async {
      final p = await prefs({oldKey: false});
      await carryMovedSpacePreferences(p);

      await p.remove(newKey);
      await carryMovedSpacePreferences(p);

      expect(p.containsKey(newKey), isFalse);
    });
  });
}
