// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The live profile copies an open card reads: how they are asked for again,
/// and the version their pictures are fetched by.
library;

import 'dart:async';
import 'dart:convert';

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
_world(Future<http.Response> Function(http.Request) answer) {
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

  test('a refetch that fails drops the held copy', () async {
    final world = _world((request) async => http.Response('{}', 500));
    final notifier = world.container.read(
      memberProfileOverridesProvider.notifier,
    );
    notifier
      ..applyKnown(_held('a'))
      ..applyKnown(_held('b'));

    world.events.add(const api.MemberTimeoutChanged(userId: 'a'));
    await _settle();

    expect(world.container.read(memberProfileOverridesProvider).keys, ['b']);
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
