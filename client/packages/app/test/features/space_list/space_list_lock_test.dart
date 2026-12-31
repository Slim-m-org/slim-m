// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The lock itself: what opens it, what does not, and what its bytes give away.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_lock.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_records.dart';

import 'space_list_rig.dart';

SpaceRecords _records(Iterable<ListedSpace> spaces) => SpaceRecords({
  for (final space in spaces)
    spaceKeyOf(space.origin): SpaceRecord.listed(space, 1),
});

void main() {
  final salt = Uint8List.fromList(List.generate(16, (i) => i));

  test(
    'the real key opens what it locked, and only for the same account',
    () async {
      final key = await makeSpaceListKey(password, userId: 'u1', salt: salt);
      final again = await makeSpaceListKey(password, userId: 'u1', salt: salt);
      expect(again.bytes, key.bytes);
      final records = _records([games, work]);
      final sealed = await lockSpaceList(records, key, userId: 'u1');

      expect(spaceListSaltOf(sealed), salt);
      expect(await openSpaceList(sealed, again, userId: 'u1'), records);
      expect(await openSpaceList(sealed, key, userId: 'u2'), isNull);
      final other = await makeSpaceListKey(
        'another one',
        userId: 'u1',
        salt: salt,
      );
      expect(await openSpaceList(sealed, other, userId: 'u1'), isNull);
    },
  );

  test('the key is not the plain password hash of the same salt', () async {
    final mine = await makeSpaceListKey(password, userId: 'u1', salt: salt);
    final theirs = await makeSpaceListKey(password, userId: 'u2', salt: salt);
    expect(mine.bytes, isNot(theirs.bytes));
  });

  test(
    'a known answer, so another version of the app still opens it',
    () async {
      final key = await makeSpaceListKey(password, userId: 'u1', salt: salt);
      expect(base64Encode(key.bytes), _knownKey);
    },
  );

  test('its size says nothing, and nothing in it can be read', () async {
    final key = await quickKey(password, userId: 'u1', salt: salt);
    final none = await lockSpaceList(const SpaceRecords(), key, userId: 'u1');
    final many = await lockSpaceList(
      _records([for (var i = 0; i < 50; i++) space('Space$i')]),
      key,
      userId: 'u1',
    );
    expect(many.length, none.length);
    final text = latin1.decode(many);
    for (final word in ['example', 'Space', 'ann', 'https']) {
      expect(text, isNot(contains(word)));
    }
    final again = await lockSpaceList(const SpaceRecords(), key, userId: 'u1');
    expect(again, isNot(none), reason: 'a fresh nonce each time');
  });

  test('a changed byte anywhere opens nothing', () async {
    final key = await quickKey(password, userId: 'u1', salt: salt);
    final sealed = await lockSpaceList(_records([games]), key, userId: 'u1');
    for (final at in [3, 20, 60, sealed.length - 1]) {
      final bent = Uint8List.fromList(sealed)..[at] ^= 1;
      expect(
        await openSpaceList(bent, key, userId: 'u1'),
        isNull,
        reason: '$at',
      );
    }
  });

  test('a newer format is told apart from a damaged one', () async {
    expect(
      () => spaceListSaltOf(Uint8List.fromList([2, ...List.filled(200, 0)])),
      throwsA(isA<SpaceListTooNew>()),
    );
    expect(() => spaceListSaltOf(Uint8List(0)), throwsFormatException);
    expect(
      () => spaceListSaltOf(Uint8List.fromList([1, 2, 3])),
      throwsFormatException,
    );
  });

  test('a list past the padding is refused, not cut', () async {
    final key = await quickKey(password, userId: 'u1', salt: salt);
    await expectLater(
      lockSpaceList(
        _records([for (var i = 0; i < 300; i++) space('Space$i')]),
        key,
        userId: 'u1',
      ),
      throwsA(isA<SpaceListTooBig>()),
    );
  });
}

const _knownKey = 'G2MMPdA80FEv+s0JC82jZ1CIFC6Kf/v8dUnv0TZdUw0=';
