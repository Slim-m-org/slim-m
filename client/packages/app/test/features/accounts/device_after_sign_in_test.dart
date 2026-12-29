// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the next person signed in here sees and can do.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/person_departure.dart';
import 'package:slimm_app/src/features/modules/providers/running_game.dart';
import 'package:slimm_app/src/features/voice/providers/jellyfin_credential_store.dart';
import 'package:slimm_app/src/features/voice/providers/jellyfin_direct_client.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/spotify/spotify_link.dart';
import 'package:slimm_app/src/spotify/spotify_token_store.dart';
import 'package:slimm_platform/testing.dart';

import 'account_host_harness.dart';

api.TokenPair _as(String user) => api.TokenPair(
  userId: user,
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 0,
);

const _a = 'https://first.example';
const _b = 'https://second.example';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final cold in [false, true]) {
    test('a game can be left after a sign-in (cold: $cold)', () async {
      final session = api.SessionStore(tokens: cold ? null : _as('ann'));
      final container = ProviderContainer(
        overrides: [
          sessionProvider.overrideWithValue(session),
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        ],
      );
      addTearDown(container.dispose);
      container.listen(runningGameProvider, (_, _) {});
      if (!cold) {
        session.clear(end: api.SessionEnd.expired);
        await pumpEventQueue();
      }
      session.set(_as('ann'));
      await pumpEventQueue();
      final game = container.read(runningGameProvider.notifier);
      game.enter('c1', 'chess');
      expect(container.read(runningGameProvider), isNotNull);
      game.leave();
      expect(container.read(runningGameProvider), isNull);
    });
  }

  test('one person, two Spaces, both sessions ended: signing back in keeps '
      'the Spotify link and the media logins', () async {
    final h = AccountHarness(
      extraOverrides: [
        spotifyTokenStoreProvider.overrideWith(
          (ref) => SpotifyTokenStore(ref.read(keyStoreProvider)),
        ),
      ],
    );
    addTearDown(h.dispose);
    await h.seed(_a, user: 'ann-a', active: true);
    await h.seed(_b, user: 'ann-b');
    await SpotifyTokenStore(h.keys).saveAccount('Ann');
    for (final user in ['ann-a', 'ann-b']) {
      await JellyfinCredentialStore(h.keys).save(
        user,
        'http://media',
        const JellyfinSession(token: 't', userId: 'u'),
      );
    }
    await h.boot();
    final a = h.host.runtimeFor(_a)!.container;
    final b = h.host.runtimeFor(_b)!.container;
    for (final c in [a, b]) {
      c.listen(personDepartureProvider, (_, _) {});
    }
    await pumpEventQueue(times: 50);
    a.read(sessionProvider).clear(end: api.SessionEnd.expired);
    await pumpEventQueue(times: 50);
    b.read(sessionProvider).clear(end: api.SessionEnd.expired);
    await pumpEventQueue(times: 50);
    a.read(sessionProvider).set(_as('ann-a'));
    await pumpEventQueue(times: 50);
    b.read(sessionProvider).set(_as('ann-b'));
    await pumpEventQueue(times: 50);
    final jf = JellyfinCredentialStore(h.keys);
    expect(
      (
        await SpotifyTokenStore(h.keys).loadAccount(),
        await jf.load('ann-a', 'http://media') != null,
        await jf.load('ann-b', 'http://media') != null,
      ),
      ('Ann', true, true),
    );
  });
}
