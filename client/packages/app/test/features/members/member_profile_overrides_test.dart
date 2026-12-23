// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The live profile copies an open card reads: how they are asked for again,
/// and the version their pictures are fetched by.
library;

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/avatar_bytes.dart';
import 'package:slimm_app/src/features/members/providers/banner_bytes.dart';
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_platform/testing.dart';

import '../../support/fake_api.dart';

api.UserProfile _held(String id) =>
    api.UserProfile(id: id, username: id, displayName: id, createdAt: 0);

Map<String, Object?> _wire(String id) => {
  'id': id,
  'username': id,
  'display_name': id,
  'created_at': 0,
  'timed_out_until': 9,
};

({ProviderContainer container, StreamController<api.ServerEvent> events})
_world(
  Future<http.Response> Function(http.Request) answer, {
  void Function()? roster,
}) {
  final events = StreamController<api.ServerEvent>.broadcast();
  addTearDown(events.close);
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      sessionProvider.overrideWithValue(
        api.SessionStore(
          tokens: const api.TokenPair(
            userId: 'self',
            accessToken: 'access',
            refreshToken: 'refresh',
            accessExpiresAt: 0,
          ),
        ),
      ),
      liveEventsProvider.overrideWithValue(events.stream),
      mockApiOverride(answer),
      membersProvider.overrideWith((ref) async {
        roster?.call();
        return const <api.UserProfile>[];
      }),
    ],
  );
  addTearDown(container.dispose);
  return (container: container, events: events);
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 100));

http.Response _users(Iterable<String> ids) => http.Response(
  jsonEncode([for (final id in ids) _wire(id)]),
  200,
  headers: const {'content-type': 'application/json'},
);

void main() {
  test(
    'a burst of timeouts costs a couple of requests, not one each',
    () async {
      final asked = <List<String>>[];
      final world = _world((request) async {
        final ids = request.url.queryParameters['ids']!.split(',');
        asked.add(ids);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        return _users(ids);
      });
      final notifier = world.container.read(
        memberProfileOverridesProvider.notifier,
      );
      for (var i = 0; i < 64; i++) {
        notifier.applyKnown(_held('u$i'));
      }

      for (var i = 0; i < 64; i++) {
        world.events.add(api.MemberTimeoutChanged(userId: 'u$i'));
      }
      await _settle();

      expect(asked.length, lessThanOrEqualTo(2));
      final held = world.container.read(memberProfileOverridesProvider);
      expect(held.values.map((p) => p.timedOutUntil).toSet(), {9});
      expect(held, hasLength(64));
    },
  );

  group('a refetch that fails', () {
    Future<(Iterable<String>, int)> afterFailing(
      List<api.ServerEvent> sent,
    ) async {
      var rosterFetches = 0;
      final world = _world(
        (request) async => http.Response('{}', 500),
        roster: () => rosterFetches++,
      );
      world.container.listen(membersProvider, (_, _) {});
      world.container.read(memberProfileOverridesProvider.notifier)
        ..applyKnown(_held('a'))
        ..applyKnown(_held('b'));
      await _settle();
      final before = rosterFetches;

      sent.forEach(world.events.add);
      await _settle();

      final held = world.container.read(memberProfileOverridesProvider);
      return (held.keys, rosterFetches - before);
    }

    test('after a timeout drops the held copy', () async {
      final (held, refetched) = await afterFailing(const [
        api.MemberTimeoutChanged(userId: 'a'),
      ]);
      expect(held, ['b']);
      expect(refetched, 0);
    });

    test('after a profile edit keeps it', () async {
      final (held, refetched) = await afterFailing(const [
        api.ProfileChanged(userId: 'a'),
      ]);
      expect(held, ['a', 'b']);
      expect(refetched, 0);
    });

    test('after both drops it and refetches the roster', () async {
      final (held, refetched) = await afterFailing(const [
        api.ProfileChanged(userId: 'a'),
        api.MemberTimeoutChanged(userId: 'a'),
      ]);
      expect(held, ['b']);
      expect(refetched, 1);
    });
  });

  test('a request that hangs holds later ones back for 10 s at most', () {
    fakeAsync((async) {
      var asked = 0;
      final world = _world((request) async {
        if (++asked == 1) return Completer<http.Response>().future;
        return _users(request.url.queryParameters['ids']!.split(','));
      });
      world.container.read(memberProfileOverridesProvider.notifier);
      world.events.add(const api.ProfileChanged(userId: 'a'));
      async.elapse(const Duration(seconds: 1));
      world.events.add(const api.ProfileChanged(userId: 'b'));

      async.elapse(const Duration(seconds: 8));
      expect(asked, 1);
      async.elapse(const Duration(seconds: 2));
      expect(world.container.read(memberProfileOverridesProvider).keys, ['b']);
    });
  });

  test('a long retry-after holds only its own round, for 10 s', () {
    fakeAsync((async) {
      var asked = 0;
      final world = _world((request) async {
        if (++asked == 1) {
          return http.Response('{}', 429, headers: {'retry-after': '14'});
        }
        return _users(request.url.queryParameters['ids']!.split(','));
      });
      world.container.read(memberProfileOverridesProvider.notifier);
      world.events.add(const api.ProfileChanged(userId: 'a'));
      async.elapse(const Duration(seconds: 1));
      world.events.add(const api.ProfileChanged(userId: 'b'));
      async.elapse(const Duration(seconds: 8));
      expect(asked, 1);
      async.elapse(const Duration(minutes: 1));

      // The round for `a` was given up, and its retry never goes out.
      expect(world.container.read(memberProfileOverridesProvider).keys, ['b']);
      expect(asked, 2);
    });
  });

  test('a reconnect starts over, and a late old answer changes nothing', () {
    fakeAsync((async) {
      final old = Completer<http.Response>();
      var asked = 0;
      final world = _world((request) async {
        if (++asked == 1) return old.future;
        return _users(request.url.queryParameters['ids']!.split(','));
      });
      final notifier = world.container.read(
        memberProfileOverridesProvider.notifier,
      );
      world.events.add(const api.ProfileChanged(userId: 'a'));
      async.elapse(const Duration(seconds: 1));

      notifier.clear();
      world.events.add(const api.ProfileChanged(userId: 'b'));
      async.elapse(const Duration(seconds: 1));
      expect(world.container.read(memberProfileOverridesProvider).keys, ['b']);

      old.complete(_users(['a']));
      async.elapse(const Duration(seconds: 1));
      expect(world.container.read(memberProfileOverridesProvider).keys, ['b']);
    });
  });

  test('both pictures are fetched by their version', () async {
    final urls = <String>[];
    final world = _world((request) async {
      urls.add('${request.url.path}?${request.url.query}');
      return http.Response.bytes([1], 200);
    });

    final avatar = avatarBytesProvider((userId: 'u', updatedAt: 5));
    final banner = bannerBytesProvider((userId: 'u', updatedAt: 6));
    world.container
      ..listen(avatar, (_, _) {})
      ..listen(banner, (_, _) {});
    await world.container.read(avatar.future);
    await world.container.read(banner.future);

    expect(urls, ['/users/u/avatar?v=5', '/users/u/banner?v=6']);
  });
}
