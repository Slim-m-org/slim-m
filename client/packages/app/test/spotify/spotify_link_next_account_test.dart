// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Spotify link of somebody who signed out is not there for the next
/// person on the device, whose settings would name them and could share their
/// track.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account_services.dart';
import 'package:slimm_app/src/features/members/providers/activity_publisher.dart';
import 'package:slimm_app/src/features/voice/providers/jellyfin_credential_store.dart';
import 'package:slimm_app/src/features/voice/providers/jellyfin_direct_client.dart';
import 'package:slimm_app/src/features/voice/providers/voice_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/push/providers/push_controller.dart';
import 'package:slimm_app/src/spotify/spotify_link.dart';
import 'package:slimm_app/src/spotify/spotify_link_status.dart';
import 'package:slimm_platform/testing.dart';

import '../features/voice/voice_controller_harness.dart';
import '../support/fake_sync.dart';
import 'spotify_rig.dart';

const _next = api.TokenPair(
  userId: 'cleo',
  accessToken: 'c',
  refreshToken: 'c',
  accessExpiresAt: 0,
);
const _media = 'http://media:8096';

class _NoopPush extends PushController {
  _NoopPush(super.ref);

  @override
  Future<void> register() async {}
}

Future<SpotifyRig> _linkedThenHandedOver() async {
  final keys = InMemoryKeyStore();
  await JellyfinCredentialStore(
    keys,
  ).save('self', _media, const JellyfinSession(token: 't', userId: 'u'));
  final rig = SpotifyRig(
    keys: keys,
    overrides: [
      syncControllerProvider.overrideWith(NoopSyncController.new),
      pushControllerProvider.overrideWith(_NoopPush.new),
      storeProvider.overrideWith((ref) async => throw StateError('n/a')),
      voiceControllerProvider.overrideWith(
        (ref) => VoiceController(ref, session: FakeSession()),
      ),
    ],
  );
  addTearDown(rig.dispose);
  await rig.start();
  await rig.linker.begin();
  await rig.linker.handleCallback(rig.redirect());
  expect(
    rig.container.read(spotifyLinkStatusProvider),
    isA<SpotifyConnected>(),
  );

  await signOutVia(rig.container.read);
  expect(rig.container.read(sessionProvider).isSignedIn, isFalse);
  rig.container.read(sessionProvider).set(_next);
  await rig.settle();
  return rig;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('control: the media server login goes with the sign-out', () async {
    final rig = await _linkedThenHandedOver();
    expect(
      await JellyfinCredentialStore(rig.keys).load('self', _media),
      isNull,
    );
  });

  test('the Spotify tokens and name go with the sign-out', () async {
    final rig = await _linkedThenHandedOver();
    final store = rig.container.read(spotifyTokenStoreProvider);
    expect(await store.loadAccount(), isNull);
    expect(await store.load(), isNull);
  });

  test('the next person is not shown as linked', () async {
    final rig = await _linkedThenHandedOver();
    expect(
      rig.container.read(spotifyLinkStatusProvider),
      isA<SpotifyUnlinked>(),
    );
  });

  test("the next person's switch does not read the last one's track", () async {
    final rig = await _linkedThenHandedOver();
    rig.spotify.clear();
    rig.calls.clear();
    rig.container.read(activityPublisherProvider);
    for (var i = 0; i < 20; i++) {
      await rig.settle();
    }
    await rig.container.read(shareSpotifyProvider.notifier).setEnabled(true);
    for (var i = 0; i < 20; i++) {
      await rig.settle();
    }
    expect(rig.spotify, isEmpty);
    expect(rig.calls, isNot(contains('PUT /presence/activity')));
  });
}
