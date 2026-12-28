// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An encrypted call never dials before it can encrypt, and a normal one knows nothing of it.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/start_bitrate_room.dart';

import 'support/no_audio_devices.dart';
import 'support/seal_fakes.dart';
import 'support/session_fakes.dart';

class _Room extends InstantRoom {
  _Room(this.dialled);

  final List<String> dialled;

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async =>
      dialled.add(url);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<String> plain;
  late List<String> sealed;
  late VoiceSession session;

  setUp(() {
    plain = [];
    sealed = [];
    session = VoiceSession(
      roomFactory: () => _Room(plain),
      sealedRoomFactory: (_) => _Room(sealed),
      audioDevices: const NoAudioDevices(),
    );
    addTearDown(session.dispose);
  });

  Future<void> join(CallSeal seal) => session.joinSealed(
        seal,
        url: 'ws://sfu',
        token: 't',
        microphoneEnabled: false,
      );

  test('with a key in place the encrypted room is dialled', () async {
    await join(
      CallSeal(factory: FakeCryptors())..useOwnKey(1, keyNamed('a1')),
    );
    expect(session.state, VoiceSessionState.connected);
    expect([
      plain,
      sealed
    ], [
      isEmpty,
      ['ws://sfu']
    ]);
  });

  test('without a key nothing is dialled, and the failure says why', () async {
    await join(CallSeal(factory: FakeCryptors()));
    expect(session.state, VoiceSessionState.failed);
    expect(session.lastError, isA<CallKeyMissing>());
    expect([plain, sealed], [isEmpty, isEmpty]);
  });

  test('a normal call is built as before', () async {
    await session.join(url: 'ws://sfu', token: 't', microphoneEnabled: false);
    expect([
      plain,
      sealed
    ], [
      ['ws://sfu'],
      isEmpty
    ]);
    expect(callPeerFactory(web: false, windows: false), isNull);
  });
}
