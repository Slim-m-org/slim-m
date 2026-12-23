// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The party's media server address comes from its bot, so nothing is asked of
/// it until this viewer has turned direct play on. See
/// docs/decisions/0050-watch-party-sync-authority-and-direct-play.md.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:slimm_app/src/features/voice/providers/direct_play_controller.dart';
import 'package:slimm_app/src/features/voice/providers/direct_play_eligibility.dart';
import 'package:slimm_app/src/features/voice/providers/jellyfin_direct_client.dart';

import 'direct_play_fakes.dart';

Future<void> _settle() => Future<void>.delayed(Duration.zero);

void main() {
  test('an offer alone asks the media server nothing', () async {
    final rig = Rig();
    final c = DirectPlayController(rig.env(), 'call-1');
    await c.onRoom(room(rig));
    await c.recheck();
    expect(rig.mediaCalls, isEmpty);
    expect(c.current.block, isNull, reason: 'the choice is still offered');
  });

  test('turning it on checks the server, then plays', () async {
    final rig = Rig();
    final c = DirectPlayController(rig.env(), 'call-1');
    await c.onRoom(room(rig));
    await c.enable();
    await _settle();
    expect(rig.mediaCalls, [
      'GET /System/Info/Public',
      'GET /Users/u-jelly/Items/item-1',
    ]);
    expect(c.current.phase, DirectPlayPhase.playing);
  });

  test('turning it on for an unreachable server says so', () async {
    final rig = Rig(reachable: false);
    final c = DirectPlayController(rig.env(), 'call-1');
    await c.onRoom(room(rig));
    await c.enable();
    expect(c.current.block, DirectPlayBlock.unreachable);
    expect(rig.mediaCalls, ['GET /System/Info/Public']);
    expect(rig.players, isEmpty);
  });

  test('once turned off, a new party server is not asked', () async {
    final rig = Rig();
    final c = DirectPlayController(rig.env(), 'call-1', enabled: true);
    await c.onRoom(room(rig));
    await c.disable();
    rig.mediaCalls.clear();
    await c.onRoom(room(rig, offer: null));
    await c.onRoom(room(rig));
    await c.recheck();
    expect(rig.mediaCalls, isEmpty);
  });

  test('turned off while the server is asked, it never starts', () async {
    for (var steps = 0; steps < 20; steps++) {
      final rig = Rig();
      final c = DirectPlayController(rig.env(), 'call-1');
      await c.onRoom(room(rig));
      final on = c.enable();
      for (var i = 0; i < steps; i++) {
        await Future<void>.microtask(() {});
      }
      await c.disable();
      await on;
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(c.current.enabled, isFalse, reason: 'after $steps steps');
      expect(c.current.phase, DirectPlayPhase.off, reason: 'after $steps');
      expect(rig.players.where((p) => !p.disposed), isEmpty);
      c.dispose();
    }
  });

  group('redirects', () {
    Future<List<String>> ask(
      String location, {
      String base = 'http://media.example:8096',
    }) async {
      final asked = <String>[];
      final following = <bool>[];
      final client = JellyfinDirectClient(
        MockClient((request) async {
          asked.add('${request.url}');
          following.add(request.followRedirects);
          if (asked.length > 1) return http.Response('{}', 200);
          return http.Response('', 302, headers: {'location': location});
        }),
        deviceId: 'test',
      );
      await client.reachable(base);
      expect(following, everyElement(isFalse));
      return asked;
    }

    for (final location in [
      'http://elsewhere.example/System/Info/Public',
      '//elsewhere.example/System/Info/Public',
      'http://media.example:9000/System/Info/Public',
    ]) {
      test('to $location is not followed', () async {
        expect(await ask(location), hasLength(1));
      });
    }

    test('from https down to http is not followed', () async {
      expect(
        await ask(
          'http://media.example/System/Info/Public',
          base: 'https://media.example',
        ),
        hasLength(1),
      );
    });

    for (final location in [
      '/base/System/Info/Public',
      'https://media.example/System/Info/Public',
    ]) {
      test('to $location on the same server is followed', () async {
        expect(await ask(location, base: 'http://media.example'), hasLength(2));
      });
    }
  });
}
