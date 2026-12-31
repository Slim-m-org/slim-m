// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The look at the sound devices ends with the call, however the call ends.
library;

import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/rtc.dart';
import 'package:slimm_rtc/src/pulse_audio.dart';
import 'package:slimm_rtc/src/voice_audio_facts.dart';

import 'support/no_audio_devices.dart';

class _Room extends lk.Room {
  @override
  Future<void> connect(
    String url,
    String token, {
    lk.ConnectOptions? connectOptions,
    lk.RoomOptions? roomOptions,
    lk.FastConnectOptions? fastConnectOptions,
  }) async {}
}

const _mics = '[{"name":"low","sample_specification":"s16le 1ch 16000Hz"},'
    '{"name":"good","sample_specification":"s16le 1ch 48000Hz"}]';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final (how, end) in [
    ('left', (VoiceSession s) => s.leave()),
    ('disposed', (VoiceSession s) => s.dispose()),
  ]) {
    test('a session $how in a call stops asking and says nothing more', () {
      fakeAsync((time) {
        var asked = 0;
        final session = VoiceSession(
          audioDevices: const NoAudioDevices(),
          roomFactory: _Room.new,
          mobile: false,
          pulse: PulseAudio(
            run: (args) async {
              if (args.last == 'sources') asked++;
              return ProcessResult(
                0,
                0,
                switch (args.last) {
                  'sources' => _mics,
                  'get-default-source' => 'low',
                  _ => '[]',
                },
                '',
              );
            },
            subscribe: () => const Stream.empty(),
          ),
        );
        session.join(url: 'ws://x', token: 't', microphoneEnabled: false);
        time.elapse(kAudioFactsInterval * 3);
        expect(session.health.phoneMic.value?.deviceId, 'pulse:low');

        end(session);
        time.elapse(const Duration(seconds: 30));
        final before = asked;
        time.elapse(kAudioFactsInterval * 30);
        expect(asked, before);
        expect(session.health.phoneMic.value, isNull);
      });
    }, skip: Platform.isLinux ? false : 'reads the Linux sound server');
  }
}
