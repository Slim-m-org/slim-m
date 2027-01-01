// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A person's devices around the official Space, which keeps their list.
library;

import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' hide Device;
import 'package:slimm_app/src/features/space_list/providers/space_list_keeper.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_records.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

import 'space_list_rig.dart';

void main() {
  late ListServer server;
  setUp(() => server = ListServer());

  Future<Device> first() async {
    final device = Device(server, signedInTo: [space('Home'), games, work]);
    expect(await device.keeper.turnOn(password), isTrue);
    return device;
  }

  test(
    'nothing is kept, and nobody is asked, until it is switched on',
    () async {
      final device = Device(server, signedInTo: [space('Home'), games]);
      device.keeper.spacesChanged();
      await device.keeper.sync();
      expect(server.asked, isEmpty);
      expect(device.offered, isEmpty);
      expect(await device.stored, isNull);
    },
  );

  test('a fresh device sees the other Spaces after one sign-in', () async {
    await first();
    final second = Device(server);
    await second.signInHome();
    expect(second.offered, ['Games', 'Work']);
    expect(second.keeper.offered.first.username, 'ann');
    expect(second.keeper.problem, isNull);
  });

  test('a wrong password switches nothing on', () async {
    final device = Device(server, signedInTo: [space('Home'), games]);
    await expectLater(
      device.keeper.turnOn('a typing mistake'),
      throwsA(isA<ForbiddenException>()),
    );
    expect(server.sealed, isNull);
    expect(device.keeper.saved.on, isFalse);
  });

  test('two devices switching it on at once share one list', () async {
    final one = Device(server, signedInTo: [space('Home'), games]);
    final two = Device(server, signedInTo: [space('Home'), work]);
    server.beforeNextWrite = () async {
      await two.keeper.turnOn(password);
    };
    expect(await one.keeper.turnOn(password), isTrue);
    expect([for (final s in one.keeper.listed) s.name], ['Games', 'Work']);
  });

  test('removing one everywhere takes it off the other device', () async {
    final one = await first();
    final two = Device(server);
    await two.signInHome();
    await two.signInTo(games);
    one.spaces.remove(games.origin);
    await one.keeper.remove(games.origin, everywhere: true);
    await one.keeper.sync();
    await two.keeper.sync();
    expect(two.left, [games.origin]);
    expect(two.offered, ['Work']);
    expect(one.offered, isEmpty, reason: 'signed in to Work there');
  });

  test('a removal waits for a call or an unsent message', () async {
    final one = await first();
    final two = Device(server, signedInTo: [games]);
    await two.signInHome();
    two.busy.add(games.origin);
    one.spaces.remove(games.origin);
    await one.keeper.remove(games.origin, everywhere: true);
    await one.keeper.sync();
    await two.keeper.sync();
    expect(two.left, isEmpty);
    two.busy.clear();
    await two.keeper.sync();
    expect(two.left, [games.origin]);
  });

  test('nothing is left before it is known who is signed in there', () async {
    for (final trial in [true, false]) {
      server = ListServer();
      final one = await first();
      final two = Device(server, signedInTo: [games]);
      await two.signInHome();
      two.signInUnknown(games);
      one.spaces.remove(games.origin);
      await one.keeper.remove(games.origin, everywhere: true);
      await two.keeper.sync();
      expect(two.left, isEmpty, reason: 'it could be a trial account');
      two.signIn(games, trial: trial);
      two.keeper.spacesChanged();
      await pumpEventQueue();
      expect(two.left, trial ? isEmpty : [games.origin]);
      two.keeper.dispose();
    }
  });

  test('while it waits only this device is asked', () {
    fakeAsync((time) {
      late Device two;
      () async {
        final one = await first();
        two = Device(server, signedInTo: [games]);
        await two.signInHome();
        two.busy.add(games.origin);
        one.spaces.remove(games.origin);
        await one.keeper.remove(games.origin, everywhere: true);
        await two.keeper.sync();
      }();
      time.flushMicrotasks();
      server.asked.clear();
      time.elapse(const Duration(minutes: 30));
      expect(two.left, isEmpty);
      two.busy.clear();
      time.elapse(const Duration(minutes: 1));
      expect(two.left, [games.origin]);
      expect(server.asked, isEmpty);
      two.keeper.dispose();
      expect(time.pendingTimers, isEmpty);
    });
  });

  test('a first look at the list never signs out of a removed Space', () async {
    final one = await first();
    one.spaces.remove(games.origin);
    await one.keeper.remove(games.origin, everywhere: true);
    await one.keeper.sync();
    final two = Device(server, signedInTo: [games]);
    await two.signInHome();
    expect(two.left, isEmpty);
    await one.keeper.sync();
    expect(one.offered, ['Games'], reason: 'it is back on the list');
  });

  test('signing in again puts a removed one back', () async {
    final one = await first();
    one.spaces.remove(games.origin);
    await one.keeper.remove(games.origin, everywhere: true);
    await one.keeper.sync();
    await one.signInTo(games);
    expect(one.left, isEmpty);
    final two = Device(server);
    await two.signInHome();
    expect(two.offered, ['Games', 'Work']);
  });

  test('taken off this device only, it stays on the others', () async {
    final one = await first();
    one.spaces.remove(games.origin);
    await one.keeper.remove(games.origin, everywhere: false);
    expect(one.offered, isEmpty);
    await one.start().sync();
    expect(one.offered, isEmpty, reason: 'after a restart too');
    final two = Device(server);
    await two.signInHome();
    expect(two.offered, contains('Games'));
  });

  test('a cancelled sign-out removes nothing', () async {
    final one = await first();
    final done = await one.keeper.remove(
      games.origin,
      everywhere: true,
      signOut: () async => false,
    );
    expect(done, isFalse);
    await one.keeper.sync();
    expect(one.left, isEmpty);
  });

  test(
    'a Space left out goes off every device and is not added again',
    () async {
      final one = await first();
      final two = Device(server);
      await two.signInHome();
      await one.keeper.setLeftOut(work, leftOut: true);
      await two.keeper.sync();
      expect(two.offered, ['Games']);
      one.keeper.spacesChanged();
      await one.keeper.sync();
      expect(one.keeper.leftOut(work.origin), isTrue);
      await one.keeper.setLeftOut(work, leftOut: false);
      await two.keeper.sync();
      expect(two.offered, ['Games', 'Work']);
    },
  );

  test('two devices writing at once lose nothing', () async {
    final one = await first();
    final two = Device(server);
    await two.signInHome();
    final extra = space('Extra');
    server.beforeNextWrite = () async {
      await one.keeper.setLeftOut(work, leftOut: true);
    };
    two.signIn(extra);
    await two.keeper.sync();
    await one.keeper.sync();
    for (final device in [one, two]) {
      expect(device.keeper.leftOut(work.origin), isTrue);
      expect(
        [for (final s in device.keeper.listed) s.name],
        ['Extra', 'Games'],
      );
    }
  });

  test('a trial account never goes on the list', () async {
    final device = Device(server, signedInTo: [space('Home')])
      ..signIn(games, trial: true);
    await device.keeper.turnOn(password);
    expect(device.keeper.listed, isEmpty);
  });

  test('the official Space is not told about itself', () async {
    final device = await first();
    expect([for (final s in device.keeper.listed) s.name], ['Games', 'Work']);
  });

  test('a Space with an endless name does not stop the others', () async {
    final device = Device(server, signedInTo: [space('Home'), games]);
    await device.keeper.turnOn(password);
    device.signInAs(
      Uri.parse('https://long.example'),
      name: 'N' * 40000,
      username: 'u' * 40000,
    );
    await device.keeper.sync();
    expect(device.keeper.problem, isNull);
    final writes = server.writes;
    await device.keeper.sync();
    expect(server.writes, writes);
    final two = Device(server);
    await two.signInHome();
    expect(two.offered, ['Games', 'N' * maxListedName]);
  });

  test('nothing is written while nothing changed', () async {
    final device = await first();
    final before = server.writes;
    device.keeper.spacesChanged();
    await device.keeper.sync();
    await device.start().sync();
    expect(server.writes, before);
  });

  test('after a password change both old and new devices go on', () async {
    final one = await first();
    server.password = 'a brand new one';
    await one.keeper.passwordChanged(
      current: password,
      next: 'a brand new one',
    );
    expect(one.keeper.saved.keys, hasLength(1));
    final two = Device(server);
    await two.signInHome('a brand new one');
    expect(two.offered, ['Games', 'Work']);
    final late = Device(server);
    await late.signInHome(password);
    expect(late.offered, isEmpty, reason: 'the old password opens nothing');
  });

  test('a change the server missed is made up for later', () async {
    final one = await first();
    server.instead = (_) => http.Response('', 503);
    await one.keeper.passwordChanged(
      current: password,
      next: 'a brand new one',
    );
    server
      ..instead = null
      ..password = 'a brand new one';
    await one.start().sync();
    final two = Device(server);
    await two.signInHome('a brand new one');
    expect(two.offered, ['Games', 'Work']);
  });

  test('after a reset, a device that knew the list locks it again', () async {
    final one = await first();
    server.password = 'set by reset';
    final fresh = Device(server);
    await fresh.signInHome('set by reset');
    expect(fresh.keeper.saved.on, isFalse, reason: 'it opened nothing');

    await one.signInHome('set by reset');
    expect(await fresh.keeper.turnOn('set by reset'), isTrue);
    expect(fresh.offered, ['Games', 'Work']);
  });

  test('with no such device left, a new list can be started', () async {
    await first();
    server.password = 'set by reset';
    final fresh = Device(server, signedInTo: [games]);
    await fresh.signInHome('set by reset');
    expect(await fresh.keeper.turnOn('set by reset'), isFalse);
    await expectLater(
      fresh.keeper.turnOn('a typing mistake', startOver: true),
      throwsA(isA<ForbiddenException>()),
    );
    expect(await fresh.keeper.turnOn('set by reset', startOver: true), isTrue);
    expect([for (final s in fresh.keeper.listed) s.name], ['Games']);
  });

  test(
    'switched off, the Space keeps nothing and devices keep theirs',
    () async {
      final one = await first();
      final two = Device(server);
      await two.signInHome();
      await one.keeper.turnOff();
      expect(server.sealed, isNull);
      await two.keeper.sync();
      expect(two.keeper.saved.on, isFalse);
      expect(two.keeper.saved.keys, isEmpty);
      expect(two.offered, ['Games', 'Work']);
      await two.keeper.remove(games.origin, everywhere: false);
      expect(two.offered, ['Work']);
    },
  );

  test('no longer kept there, signing in says so and it can go off', () async {
    final one = await first();
    server.instead = (_) => jsonHttpResponse({'error': 'not found'}, 404);
    await one.signInHome();
    expect(one.keeper.problem, SpaceListProblem.notKept);
    await one.keeper.turnOff();
    expect(one.keeper.saved.on, isFalse);
    expect(one.keeper.problem, isNull);
  });

  test('signing out of the official Space takes the list along', () async {
    await first();
    final borrowed = Device(server);
    await borrowed.signInHome();
    borrowed.spaces.clear();
    await borrowed.keeper.personLeft(me);
    expect(borrowed.offered, isEmpty);
    expect(await borrowed.stored, isNull);
    expect(server.sealed, isNotNull);
  });

  test('somebody else leaving says nothing about this list', () async {
    final one = await first();
    await one.keeper.personLeft('another person');
    expect(one.keeper.saved.on, isTrue);
  });

  test('an older server is asked once at sign-in and left alone', () async {
    server.instead = (_) => jsonHttpResponse({'error': 'not found'}, 404);
    final device = Device(server, signedInTo: [games]);
    await device.signInHome();
    expect(device.keeper.saved.on, isFalse);
    expect(server.asked, hasLength(1));
  });

  test('a list from a newer app is not touched', () async {
    final one = await first();
    server.sealed = server.sealed!..[0] = 2;
    final before = server.writes;
    await one.keeper.setLeftOut(work, leftOut: true);
    expect(one.keeper.problem, SpaceListProblem.tooNew);
    expect(server.writes, before);
  });

  test('an old copy put back by the server is written over', () async {
    final one = await first();
    final old = server.sealed!;
    await one.keeper.setLeftOut(work, leftOut: true);
    server.sealed = old;
    await one.keeper.sync();
    final two = Device(server);
    await two.signInHome();
    expect(two.offered, ['Games']);
  });

  test('what the Space holds and is sent shows none of it', () async {
    await first();
    final held = latin1.decode(server.sealed!);
    for (final word in ['games', 'work', 'ann', password]) {
      expect(held.toLowerCase(), isNot(contains(word)));
    }
  });
}
