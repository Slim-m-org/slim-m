// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a browser stores of the list: never the key, and no list where it
/// stores no sign-in either (decisions 0141 and 0174).
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_keeper.dart';
import 'package:slimm_app/src/providers/web_session.dart';

import 'space_list_rig.dart';

void main() {
  late ListServer server;
  setUp(() async {
    server = ListServer();
    final device = Device(server, signedInTo: [space('Home'), games, work]);
    await device.keeper.turnOn(password);
  });

  test('a page with a kept sign-in stores the list and not the key', () async {
    final tab = Device(server, mode: WebSessionMode.cookie);
    await tab.signInHome();
    expect(tab.keeper.saved.keys, hasLength(1));
    final stored = jsonDecode((await tab.stored)!) as Map<String, dynamic>;
    expect(stored['keys'], isEmpty);
    await tab.keeper.setLeftOut(work, leftOut: true);
    expect(tab.keeper.problem, isNull);

    tab.start();
    await tab.keeper.sync();
    expect(tab.offered, ['Games']);
    expect(tab.keeper.problem, SpaceListProblem.notOpen);
    expect(await tab.keeper.turnOn(password), isTrue);
    expect(tab.keeper.problem, isNull);
  });

  test(
    'a password changed after a reload still locks the list again',
    () async {
      final tab = Device(server, mode: WebSessionMode.cookie);
      await tab.signInHome();
      tab.start();
      await tab.keeper.sync();
      expect(tab.keeper.problem, SpaceListProblem.notOpen);
      server.password = 'a brand new one';
      await tab.keeper.passwordChanged(
        current: password,
        next: 'a brand new one',
      );
      expect(tab.keeper.problem, isNull);
      final phone = Device(server);
      await phone.signInHome('a brand new one');
      expect(phone.offered, ['Games', 'Work']);
    },
  );

  test('a page that keeps no sign-in stores nothing of it', () async {
    final tab = Device(server, mode: WebSessionMode.memory);
    await tab.signInHome();
    expect(tab.offered, ['Games', 'Work']);
    await tab.keeper.sync();
    expect(tab.offered, ['Games', 'Work'], reason: 'while the page is open');
    expect(await tab.stored, isNull);
    tab.start();
    await tab.keeper.sync();
    expect(tab.offered, isEmpty);
  });

  test('a no stands after a reload, saying neither who nor where', () async {
    final tab = Device(server, mode: WebSessionMode.memory);
    await tab.signInHome(password, false);
    final stored = jsonDecode((await tab.stored)!) as Map<String, dynamic>;
    expect(stored.keys, ['declined']);
    tab.start();
    await tab.signInHome(password, null);
    expect(tab.keeper.asks, isFalse);
  });
}
