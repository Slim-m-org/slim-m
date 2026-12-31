// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A device follows a list it did not start only after a yes, and a list never
/// takes a sign-in or a later change away by what it claims (decision 0174).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' hide Device;
import 'package:slimm_app/src/features/space_list/providers/space_list_keeper.dart';
import 'package:slimm_app/src/features/space_list/providers/space_list_records.dart';

import 'space_list_rig.dart';

const _ever = 0x7fffffffffffffff;

SpaceRecords _records(Map<ListedSpace, SpaceRecord> of) => SpaceRecords({
  for (final MapEntry(:key, :value) in of.entries)
    spaceKeyOf(key.origin): value,
});

class _Sink implements LogSink {
  final records = <LogRecord>[];
  @override
  void write(LogRecord record) => records.add(record);
}

void main() {
  late ListServer server;
  setUp(() => server = ListServer());

  Future<Device> first() async {
    final device = Device(server, signedInTo: [space('Home'), games, work]);
    expect(await device.keeper.turnOn(password), isTrue);
    return device;
  }

  test('before the yes nothing is shown, sent or left behind', () async {
    await first();
    final writes = server.writes;
    final extra = space('Extra');
    final two = Device(server, signedInTo: [extra]);
    await two.signInHome(password, null);
    expect(two.keeper.asks, isTrue);
    two.keeper.spacesChanged();
    await two.keeper.sync();
    await two.signInTo(space('More'));
    expect(two.offered, isEmpty);
    expect(two.keeper.saved.on, isFalse);
    expect(await two.stored, isNull);
    expect(server.writes, writes);
    final again = two.start();
    await again.sync();
    expect(await two.stored, isNull);
    expect(server.writes, writes);
  });

  test('a yes shows them, and what is added here goes there', () async {
    await first();
    final two = Device(server, signedInTo: [space('Extra')]);
    await two.signInHome();
    expect(two.keeper.asks, isFalse);
    expect(two.offered, ['Games', 'Work']);
    final three = Device(server);
    await three.signInHome();
    expect(three.offered, ['Extra', 'Games', 'Work']);
  });

  test('a no stands on this device, and settings can still open it', () async {
    await first();
    final two = Device(server);
    await two.signInHome(password, false);
    expect(await two.stored, isNot(contains('example')));
    await two.keeper.personLeft(me);
    two.start();
    server.asked.clear();
    await two.signInHome(password, null);
    expect(two.keeper.asks, isFalse);
    expect(server.asked, isEmpty);
    expect(await two.keeper.turnOn(password), isTrue);
    expect(two.offered, ['Games', 'Work']);
  });

  test(
    'a password changed where the list is not open keeps it whole',
    () async {
      await first();
      for (final show in [false, null]) {
        final old = server.password;
        final next = 'new after $show';
        final two = Device(server, signedInTo: [space('Extra')]);
        await two.signInHome(old, show);
        final before = await two.stored;
        server.password = next;
        await two.keeper.passwordChanged(current: old, next: next);
        expect(two.keeper.saved.on, isFalse, reason: 'nobody said yes');
        expect(await two.stored, before);
        final three = Device(server);
        await three.signInHome(next);
        expect(three.offered, ['Games', 'Work']);
        if (show != null) continue;
        await two.keeper.answer(show: true);
        expect(two.offered, ['Games', 'Work']);
        expect(two.keeper.problem, isNull);
      }
    },
  );

  test('somebody else on this device is asked for themselves', () async {
    await first();
    final two = Device(server);
    await two.signInHome(password, false);
    two.userId = 'somebody else';
    await server.plant(_records({games: SpaceRecord.listed(games, 1)}));
    await two.signInHome(password, null);
    expect(two.keeper.asks, isFalse, reason: 'locked for another account');
    expect(server.asked, contains('POST /me/space-list/open'));
  });

  test('a list that does not open changes nothing', () async {
    await server.plant(
      _records({games: SpaceRecord.listed(games, 1)}),
      password: 'before the reset',
    );
    final sealed = server.sealed;
    final two = Device(server, signedInTo: [work]);
    await two.signInHome(password, null);
    expect(two.keeper.asks, isFalse);
    expect(two.keeper.saved.on, isFalse);
    expect(await two.stored, isNull);
    expect(server.sealed, same(sealed));
  });

  test('the question goes with the session it was for', () async {
    await first();
    final two = Device(server);
    await two.signInHome(password, null);
    two.spaces.clear();
    expect(two.keeper.asks, isFalse);
    await two.keeper.answer(show: true);
    expect(two.keeper.saved.on, isFalse);
  });

  test('a time far ahead is not believed, at first look or later', () async {
    final now = DateTime(2027).millisecondsSinceEpoch;
    DateTime clock() => DateTime.fromMillisecondsSinceEpoch(now);
    for (final at in [_ever, now + const Duration(days: 2).inMilliseconds]) {
      await server.plant(_records({games: SpaceRecord.gone(at)}));
      final two = Device(server, signedInTo: [games], clock: clock);
      await two.signInHome();
      expect(two.left, isEmpty, reason: 'first look, $at');
      expect(two.keeper.saved.records.of(games.origin)!.at, lessThan(at));
      await server.plant(
        _records({games: SpaceRecord.gone(at)}),
        password: password,
      );
      await two.signInHome();
      expect(two.left, isEmpty, reason: 'later, $at');
      await two.keeper.sync();
      expect(server.writes, 0, reason: 'and it is not fought over');
    }
  });

  test(
    'a removal just inside the limit does not sign out at first look',
    () async {
      final now = DateTime(2027).millisecondsSinceEpoch;
      final edge = now + const Duration(days: 1).inMilliseconds;
      await server.plant(_records({games: SpaceRecord.gone(edge)}));
      final two = Device(
        server,
        signedInTo: [games],
        clock: () => DateTime.fromMillisecondsSinceEpoch(now),
      );
      await two.signInHome();
      await two.keeper.sync();
      expect(two.left, isEmpty);
    },
  );

  test('signed out by a removal, the row stays with a note', () async {
    final one = await first();
    final two = Device(server, signedInTo: [games]);
    await two.signInHome();
    one.spaces.remove(games.origin);
    await one.keeper.remove(games.origin, everywhere: true);
    await two.keeper.sync();
    expect(two.left, [games.origin]);
    List<String> noted() => [
      for (final s in two.keeper.signedOutElsewhere) s.name,
    ];
    expect(noted(), ['Games']);
    expect(two.offered, ['Work']);
    two.start();
    await two.keeper.sync();
    expect(noted(), ['Games'], reason: 'after a restart too');
    await two.keeper.remove(games.origin, everywhere: false);
    expect(noted(), isEmpty);
    await one.signInTo(games);
    await two.keeper.sync();
    expect(two.offered, ['Games', 'Work'], reason: 'joined again elsewhere');
  });

  test('two accounts in one Space do not write over each other', () async {
    final one = Device(server, signedInTo: [space('Home'), games]);
    await one.keeper.turnOn(password);
    final other = space('Games', username: 'bob');
    final two = Device(server, signedInTo: [other]);
    final writes = server.writes;
    await two.signInHome();
    for (var i = 0; i < 4; i++) {
      await one.keeper.sync();
      await two.keeper.sync();
      one.keeper.spacesChanged();
      two.keeper.spacesChanged();
    }
    expect(server.writes - writes, 0);
  });

  test('a Space that got a new name is written down once', () async {
    final one = await first();
    final two = Device(server, signedInTo: [games]);
    await two.signInHome();
    final writes = server.writes;
    final renamed = ListedSpace(
      address: games.address,
      name: 'Game Night',
      username: 'ann',
    );
    for (final device in [one, two]) {
      device.signIn(renamed);
      await device.keeper.sync();
    }
    await one.keeper.sync();
    await two.keeper.sync();
    expect(server.writes - writes, 1);
    final three = Device(server);
    await three.signInHome();
    expect(three.offered, contains('Game Night'));
  });

  test('a change that did not get out is not called done', () async {
    final one = await first();
    server.instead = (_) => throw const TransportException('away');
    one.spaces.remove(games.origin);
    await one.keeper.remove(games.origin, everywhere: true);
    expect(one.keeper.problem, SpaceListProblem.notReached);
    expect(one.keeper.saved.unwritten, isTrue);
    server.instead = null;
    await one.start().sync();
    expect(one.keeper.saved.unwritten, isFalse);
    expect(one.keeper.problem, isNull);
  });

  test('what fails is logged for the official Space alone', () async {
    final sink = _Sink();
    AppLog.install(sink);
    addTearDown(() => AppLog.install(null));
    final one = await first();
    server.instead = (_) => throw const TransportException('away');
    sink.records.clear();
    await AppLog.scoped(() => games.origin, one.keeper.sync);
    expect(sink.records, isNotEmpty);
    expect({for (final r in sink.records) r.origin}, {official});
  });

  test('an address without https is never the official one', () async {
    final device = Device(server, officialAddress: 'http://home.example');
    expect(device.keeper.host.isOfficial('http://home.example'), isFalse);
    expect(device.keeper.host.isOfficial('https://home.example'), isFalse);
  });
}
