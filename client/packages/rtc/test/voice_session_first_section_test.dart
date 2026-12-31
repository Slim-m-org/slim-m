// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Somebody who mutes right after joining can still be heard and seen later in the call.
///
/// The muted microphone is let go of, and its section may be the one that carries everything else.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
// ignore: implementation_imports
import 'package:livekit_client/src/proto/livekit_models.pb.dart' as lk_models;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/start_bitrate_room.dart';

import 'support/native_peer.dart';
import 'support/session_fakes.dart';
import 'support/unserved_room.dart';

/// Reaches no server, and otherwise is the room of a real call.
class _Room extends lk.Room {
  // ignore: invalid_use_of_internal_member
  _Room() : super(engine: buildRoomWithStartBitrate(_options).engine);

  static const _options = lk.RoomOptions();

  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) =>
      joinUnserved(this);

  @override
  Future<void> disconnect() async {}
}

/// Lets the call go on until [done] and whatever followed at once.
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await pumpEventQueue();
  }
  await pumpEventQueue();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a mute within ten seconds of joining cuts nobody off', () async {
    final native = NativePeers()..install();
    final room = _Room();
    final session = VoiceSession(
      roomFactory: () => room,
      audioDevices: NoDevices(),
      inputGate: InputGateMonitor.disabled(),
      mobile: false,
    );
    addTearDown(session.dispose);

    final joining = session.join(url: 'wss://a.invalid', token: 't');
    await _until(() => native.calls.contains('getUserMedia'));
    answerPublish(
      room,
      NativePeers.microphone,
      'TR_mic',
      source: lk_models.TrackSource.MICROPHONE,
    );
    await joining;
    await _until(() => native.senders.isNotEmpty);
    await negotiate(room);
    expect(native.sections.single?.track, NativePeers.microphone);

    await session.setMicrophoneEnabled(false);
    await pumpEventQueue();
    await negotiate(room);

    expect(native.senders.single.track, isNull, reason: 'it was let go of');
    expect(native.cutOff, isFalse);
  });
}
