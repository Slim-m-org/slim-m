// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The member list right after a switch to a Space, when the roster is there
/// and presence is not. It used to list everybody under Offline until then.
library;

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/members/providers/presence_controller.dart';
import 'package:slimm_app/src/features/members/providers/roster_grouping.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';

import '../../support/call_header_fixture.dart' show FakePresence;
import '../../support/fake_api.dart';

api.UserProfile _person(String id) =>
    api.UserProfile(id: id, username: id, displayName: id, createdAt: 0);

const _me = api.TokenPair(
  userId: 'me',
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 0,
);

void main() {
  Future<List<String>> Function() listOf(
    List<String> ids,
    void Function(ProviderContainer container) onOpen,
  ) {
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _me)),
        channelMembersProvider(
          'c1',
        ).overrideWith((ref) async => [for (final id in ids) _person(id)]),
        presenceControllerProvider.overrideWith((ref) => FakePresence(ref, {})),
      ],
    );
    addTearDown(container.dispose);
    onOpen(container);
    final entries = container.listen(rosterEntriesProvider('c1'), (_, _) {});
    return () async {
      await container.read(channelMembersProvider('c1').future);
      await container.pump();
      return [
        for (final entry in entries.read())
          switch (entry) {
            RosterGroupLabel(:final text) => text,
            RosterMember(:final profile) => profile.id,
          },
      ];
    };
  }

  test('nobody is called offline before the server said so, and each moves as '
      'it does', () async {
    late ProviderContainer space;
    final shown = listOf(['ana', 'bo', 'cy', 'me'], (c) => space = c);
    void told(Map<String, api.PresenceState> presence) =>
        space.read(presenceControllerProvider.notifier).state = presence;

    expect(await shown(), ['ana', 'bo', 'cy', 'me']);

    told({'ana': api.PresenceState.offline});
    expect(await shown(), [
      ...['bo', 'cy'],
      ...['Online · 1', 'me'],
      ...['Offline · 1', 'ana'],
    ]);

    told({
      'ana': api.PresenceState.offline,
      'bo': api.PresenceState.online,
      'cy': api.PresenceState.away,
    });
    expect(await shown(), [
      ...['Online · 3', 'bo', 'cy', 'me'],
      ...['Offline · 1', 'ana'],
    ]);
  });

  test('a Space of several lookups is sorted once, never with those not asked '
      'about yet above Online', () async {
    final ids = [for (var i = 100; i < 350; i++) 'p$i'];
    final lists = <List<String>>[];
    late final ProviderContainer container;
    container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _me)),
        liveEventsProvider.overrideWithValue(const Stream.empty()),
        channelMembersProvider(
          'c1',
        ).overrideWith((ref) async => [for (final id in ids) _person(id)]),
        mockApiOverride((request) async {
          // The list is drawn while the next lookup is on its way.
          await container.pump();
          final asked = request.url.queryParameters['ids']!.split(',');
          return http.Response(
            jsonEncode([
              for (final id in asked) {'user_id': id, 'status': 'online'},
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        }),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(rosterEntriesProvider('c1'), (_, entries) {
      lists.add([
        for (final entry in entries)
          if (entry case RosterGroupLabel(:final text)) text,
      ]);
    });
    await container.read(channelMembersProvider('c1').future);
    await container.pump();
    await container.read(presenceControllerProvider.notifier).seed(ids);
    await container.pump();

    expect(sub.read().length, 251);
    expect(lists, [
      <String>[],
      ['Online · 250'],
    ]);
  });

  test('alone in a Space one is online from the start', () async {
    expect(await listOf(['me'], (_) {})(), ['Online · 1', 'me']);
  });
}
