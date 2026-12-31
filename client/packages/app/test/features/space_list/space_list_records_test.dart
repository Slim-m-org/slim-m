// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How two devices' records become one list.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_host.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_records.dart';

import 'space_list_rig.dart';

SpaceRecords _one(SpaceRecord record) =>
    SpaceRecords({spaceKeyOf(games.origin): record});

void main() {
  test('the newest record wins, whichever side asks', () {
    final old = _one(SpaceRecord.listed(games, 5));
    const at = 6;
    final gone = _one(const SpaceRecord.gone(at));
    expect(old.mergedWith(gone), gone);
    expect(gone.mergedWith(old), gone);
    final back = _one(SpaceRecord.listed(games, 7));
    expect(gone.mergedWith(back), back);
  });

  test('at the same time a removal wins, then a left out one', () {
    final listed = _one(SpaceRecord.listed(games, 5));
    final out = _one(const SpaceRecord.leftOut(5));
    final gone = _one(const SpaceRecord.gone(5));
    expect(listed.mergedWith(out), out);
    expect(out.mergedWith(listed), out);
    expect(gone.mergedWith(out), gone);
    expect(out.mergedWith(gone), gone);
  });

  test('two names of the same time end the same on both sides', () {
    final a = _one(SpaceRecord.listed(games, 5));
    final b = _one(
      SpaceRecord.listed(
        ListedSpace(address: games.address, name: 'Other', username: 'ann'),
        5,
      ),
    );
    expect(a.mergedWith(b), b.mergedWith(a));
  });

  test(
    'a change is stamped after what it replaces, even with a clock behind',
    () {
      final listed = _one(SpaceRecord.listed(games, 5000));
      final gone = listed.stamped(games.origin, SpaceRecord.gone, now: 10);
      expect(gone.of(games.origin), const SpaceRecord.gone(5001));
      expect(listed.mergedWith(gone), gone);
    },
  );

  test('a name is one short line, whoever wrote it', () {
    const fake = 'Bank\nbank.example\r\n\u2028\u202eelpmaxe';
    final json = {
      'address': 'https://games.example',
      'name': fake,
      'username': 'ann\n${'n' * 99}',
    };
    final read = ListedSpace.tryFromJson(spaceKeyOf(games.origin), json)!;
    final here = DeviceSpace(
      origin: games.origin,
      address: games.address,
      signedIn: true,
      username: json['username'],
      name: fake,
    ).listed;
    for (final space in [read, here]) {
      expect(space.name, 'Bank bank.example elpmaxe');
      expect(space.username, 'ann ${'n' * 28}');
    }
    final wide = ListedSpace(
      address: games.address,
      name: '\u{1F600}' * 99,
      username: '',
    );
    expect(wide.name, '\u{1F600}' * maxListedName);
    final none = ListedSpace(address: games.address, name: '\n', username: '');
    expect(none.name, 'games.example');
  });

  test('a removed Space leaves no address behind', () {
    final gone = _one(const SpaceRecord.gone(5));
    expect(jsonEncode(gone.toJson()), isNot(contains('games')));
  });

  test('the oldest removals are forgotten first', () {
    var records = const SpaceRecords();
    for (var i = 0; i < maxKeptRemovals + 5; i++) {
      records = records.stamped(
        'https://s$i.example',
        SpaceRecord.gone,
        now: i,
      );
    }
    expect(records.byKey.length, maxKeptRemovals);
    expect(records.of('https://s4.example'), isNull);
    expect(records.of('https://s5.example'), isNotNull);
  });

  test('a record that cannot be used drops itself and not the rest', () {
    final good = _one(SpaceRecord.listed(games, 5)).toJson();
    Map<String, Object?> at(String address) => {
      'state': 'in',
      'at': 1,
      'address': address,
      'name': 'x',
      'username': 'x',
    };
    final read = SpaceRecords.fromJson({
      ...good,
      'a': 5,
      'b': const {'state': 'new', 'at': 1},
      spaceKeyOf('https://work.example'): at('https://elsewhere.example'),
      spaceKeyOf('javascript://x'): at('javascript://x'),
      spaceKeyOf('https://real.example'): at('https://me@real.example'),
    });
    expect(read.byKey.keys, good.keys);
  });
}
