// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A disconnect the server forces must give the phone's audio session back.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';

import 'support/no_audio_devices.dart';
import 'support/reconnect_fakes.dart';

// ignore_for_file: experimental_member_use

class _Port implements AudioSessionPort {
  final log = <String>[];
  @override
  bool speakerPreferred = true;

  @override
  Future<void> take(lk.AudioSessionOptions options) async => log.add('take');

  @override
  Future<void> reactivate() async => log.add('reactivate');

  @override
  Future<bool> release() async {
    log.add('release');
    return false;
  }

  @override
  Future<void> restoreStandard() async => log.add('restore');
}

void main() {
  test('a server-ended call releases the audio session without a leave',
      () async {
    final port = _Port();
    late PeopleRoom room;
    final session = VoiceSession(
      roomFactory: () => room = PeopleRoom(),
      audioDevices: const NoAudioDevices(),
      audioSession: VoiceAudioSession(port: port, mobile: true),
    );
    addTearDown(session.dispose);
    await session.join(
      url: 'wss://a.invalid',
      token: 't',
      audio: const CallAudioPlan(systemCall: false, letOthersPlay: true),
    );
    expect(port.log, contains('take'));

    room.emit(lk.RoomDisconnectedEvent(
      reason: lk.DisconnectReason.participantRemoved,
    ));
    await pumpEventQueue();

    expect(session.state, VoiceSessionState.failed);
    expect(port.log, contains('release'));
  });
}
