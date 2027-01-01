// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Reads that wait for the connection ask by themselves when it takes long, and a row that is gone holds up nobody.
library;

import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/members/providers/member_presence.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster_reads.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_settling.dart';
import 'package:slimm_test_support/slimm_test_support.dart';

const _tokens = api.TokenPair(
  userId: 'u-me',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 4102444800000,
);

const _ada = api.UserProfile(
  id: 'u-ada',
  username: 'ada',
  displayName: 'Ada',
  createdAt: 0,
);

ProviderContainer _container(api.SlimmApi client) => ProviderContainer(
  overrides: [
    membersProvider.overrideWith((ref) async => const [_ada]),
    apiProvider.overrideWithValue(client),
    liveEventsProvider.overrideWithValue(const Stream.empty()),
    voiceRosterSocketLiveProvider.overrideWithValue(true),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('presence is asked for after the limit though the connect goes on', () {
    fakeAsync((async) {
      final asked = <Duration>[];
      final client = testApi((request) async {
        asked.add(async.elapsed);
        return http.Response('[]', 200);
      }, session: api.SessionStore(tokens: _tokens));
      final container = _container(client);
      container.read(syncSettlingProvider.notifier).begin();
      container.listen(presenceSeedProvider(null), (_, _) {});
      async.elapse(const Duration(seconds: 30));
      final early = [...asked];
      container.read(syncSettlingProvider.notifier).end();
      async.flushMicrotasks();
      container.dispose();
      client.close();
      async.elapse(const Duration(minutes: 1));
      expect(early, isNotEmpty);
    });
  });

  test('rows that left the screen give their turns back', () {
    fakeAsync((async) {
      final asked = <String>[];
      final client = testApi((request) async {
        final channel = request.url.pathSegments[1];
        asked.add('$channel at ${async.elapsed.inSeconds}s');
        if (channel.startsWith('hung')) await Completer<void>().future;
        return http.Response('{"participants":[]}', 200);
      }, session: api.SessionStore(tokens: _tokens));
      final container = _container(client);
      final rows = [
        for (var i = 0; i < voiceRosterReadsAtOnce; i++)
          container.listen(voiceRosterProvider('hung$i'), (_, _) {}),
      ];
      async.elapse(const Duration(seconds: 1));
      for (final row in rows) {
        row.close();
      }
      async.elapse(const Duration(seconds: 1));
      container.listen(voiceRosterProvider('new'), (_, _) {});
      async.elapse(voiceRosterRequestTimeout + const Duration(seconds: 1));
      final inTime = asked.any((a) => a.startsWith('new'));
      async.elapse(const Duration(minutes: 2));
      container.dispose();
      client.close();
      async.elapse(const Duration(minutes: 2));
      expect(inTime, isTrue);
    });
  });
}
