// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A session the server ended keeps what was saved for the same person; an
/// account deleted there, or somebody else signing in, takes it off the device.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/person_departure.dart';
import 'package:slimm_app/src/features/members/providers/profile_copy_controller.dart'
    show profileCopyLeftKey;
import 'package:slimm_app/src/features/voice/providers/encrypted_before.dart';
import 'package:slimm_app/src/features/voice/providers/jellyfin_credential_store.dart';
import 'package:slimm_app/src/features/voice/providers/jellyfin_direct_client.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/spotify/spotify_link.dart';
import 'package:slimm_app/src/spotify/spotify_token_store.dart';
import 'package:slimm_platform/testing.dart';

const _media = 'http://media:8096';

api.TokenPair _as(String user) => api.TokenPair(
  userId: user,
  accessToken: 'a',
  refreshToken: 'r',
  accessExpiresAt: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late InMemoryKeyStore keys;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      profileCopyLeftKey('ann'): '{}',
      encryptedBeforeKey('ann'): ['ben'],
    });
    keys = InMemoryKeyStore();
    await SpotifyTokenStore(keys).saveAccount('Ann');
    await JellyfinCredentialStore(
      keys,
    ).save('ann', _media, const JellyfinSession(token: 't', userId: 'u'));
  });

  /// One start of the app with [user] signed in, or nobody.
  api.SessionStore start(String? user) {
    final session = api.SessionStore(tokens: user == null ? null : _as(user));
    final container = ProviderContainer(
      overrides: [
        keyStoreProvider.overrideWithValue(keys),
        sessionProvider.overrideWithValue(session),
        preferencesProvider.overrideWith(
          (ref) => SharedPreferences.getInstance(),
        ),
        spotifyTokenStoreProvider.overrideWithValue(SpotifyTokenStore(keys)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(personDepartureProvider, (_, _) {});
    return session;
  }

  Future<void> settle() => pumpEventQueue(times: 50);
  Future<bool> encryptedWith() async => (await SharedPreferences.getInstance())
      .containsKey(encryptedBeforeKey('ann'));
  Future<bool> linked() async =>
      await SpotifyTokenStore(keys).loadAccount() != null;
  Future<bool> login() async =>
      await JellyfinCredentialStore(keys).load('ann', _media) != null;

  test('a session the server ended keeps it for the same person', () async {
    final session = start('ann');
    session.clear(end: api.SessionEnd.expired);
    await settle();
    expect((await linked(), await login()), (true, true));
    session.set(_as('ann'));
    await settle();
    expect((await linked(), await login()), (true, true));
    expect(await encryptedWith(), isTrue);
  });

  test('somebody else signing in forgets it, after a restart too', () async {
    start('ann').clear(end: api.SessionEnd.signedOut);
    await settle();
    start(null).set(_as('bob'));
    await settle();
    expect((await linked(), await login()), (false, false));
    expect(await encryptedWith(), isFalse, reason: 'it says who called whom');
  });

  test('an account deleted on the server takes it at once', () async {
    start('ann').clear(end: api.SessionEnd.accountDeleted);
    await settle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(profileCopyLeftKey('ann')), isNull);
    expect((await linked(), await login()), (false, false));
  });

  for (final returning in [false, true]) {
    test('signing out ${returning ? 'to sign in again keeps' : 'forgets'} '
        'who calls were encrypted with', () async {
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(keys),
          preferencesProvider.overrideWith(
            (ref) => SharedPreferences.getInstance(),
          ),
        ],
      );
      addTearDown(container.dispose);
      await forgetPersonOnDevice(container.read, 'ann', returning: returning);
      expect(await encryptedWith(), returning);
    });
  }
}
