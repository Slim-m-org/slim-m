// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A voice message stops with the session it was played in: after a sign-out
/// nothing goes on speaking over the sign-in screen.
library;

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/accounts/providers/account_slot.dart';
import 'package:slimm_app/src/features/messages/providers/attachment_bytes.dart';
import 'package:slimm_app/src/features/messages/providers/voice_playback.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/sync/providers/sync_session_end.dart';

import 'voice_player_fakes.dart';

const _tokens = api.TokenPair(
  userId: 'user-1',
  accessToken: 'access',
  refreshToken: 'refresh',
  accessExpiresAt: 0,
);

final _onScreen = StateProvider<bool>((ref) => true);
final _refProvider = Provider<Ref>((ref) => ref);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<({ProviderContainer container, FakePlayer player})> playing() async {
    final player = FakePlayer();
    final container = ProviderContainer(
      overrides: [
        sessionProvider.overrideWithValue(api.SessionStore(tokens: _tokens)),
        accountActiveProvider.overrideWith((ref) => ref.watch(_onScreen)),
        voicePlaybackProvider.overrideWith(() => VoicePlayback(ios: false)),
        voicePlayerFactoryProvider.overrideWithValue(() => player),
        attachmentBytesProvider.overrideWith((ref, id) async => Uint8List(4)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(voicePlaybackProvider, (_, _) {});
    await container
        .read(voicePlaybackProvider.notifier)
        .toggle(voiceMessage('a'));
    expect(container.read(voicePlaybackProvider).playing, isTrue);
    player.log.clear();
    return (container: container, player: player);
  }

  test('control: another account coming on screen pauses it', () async {
    final s = await playing();
    s.container.read(_onScreen.notifier).state = false;
    await pumpEventQueue();
    expect(s.player.log, contains('pause'));
    expect(s.container.read(voicePlaybackProvider).playing, isFalse);
  });

  test('a session that ends stops it', () async {
    final s = await playing();
    s.container.read(sessionProvider).clear();
    await clearSessionState(s.container.read(_refProvider), leaver: 'user-1');
    await pumpEventQueue();
    expect(s.player.log, isNotEmpty, reason: 'the player was told nothing');
    expect(s.container.read(voicePlaybackProvider).playing, isFalse);
  });
}
