// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An encrypted call never dials or opens a microphone before it can encrypt, and a normal one knows nothing of it.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/mic_pre_open.dart';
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

/// Writes down when the join opens it ahead, and when it publishes it.
class _Mic extends CountingMic implements MicPreOpen {
  final asks = <String>[];

  @override
  void openAhead(lk.AudioCaptureOptions options) => asks.add('opened');
  @override
  void dropAhead() {}
  @override
  Future<void> setEnabled(bool enabled, lk.AudioCaptureOptions? options) {
    asks.add('published');
    return super.setEnabled(enabled, options);
  }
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

  test('the microphone opens and is published only once the key is in place',
      () async {
    final mic = _Mic();
    final waiting = VoiceSession(
      sealedRoomFactory: (_) => _Room(sealed),
      micPort: mic,
      audioDevices: const NoAudioDevices(),
      inputGate: InputGateMonitor.disabled(),
      mobile: false,
    );
    addTearDown(waiting.dispose);
    final cryptors = FakeCryptors()..keyHold = Completer<void>();
    final joined = waiting.joinSealed(
      CallSeal(factory: cryptors)..useOwnKey(1, keyNamed('a1')),
      url: 'ws://sfu',
      token: 't',
    );
    await pumpEventQueue();
    expect(sealed, isEmpty);
    expect(mic.asks, isEmpty);

    cryptors.keyHold!.complete();
    await joined;

    expect(sealed, ['ws://sfu']);
    expect(mic.asks, ['opened', 'published']);
  });

  test('without a key no microphone is opened', () async {
    final mic = _Mic();
    final keyless = VoiceSession(
      sealedRoomFactory: (_) => _Room(sealed),
      micPort: mic,
      audioDevices: const NoAudioDevices(),
      inputGate: InputGateMonitor.disabled(),
      mobile: false,
    );
    addTearDown(keyless.dispose);

    await keyless.joinSealed(
      CallSeal(factory: FakeCryptors()),
      url: 'ws://sfu',
      token: 't',
    );

    expect(mic.asks, isEmpty);
    expect(sealed, isEmpty);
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
