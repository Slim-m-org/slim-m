// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:slimm_rtc/src/audio_facts.dart';
import 'package:slimm_rtc/src/audio_facts_reader.dart';
import 'package:slimm_rtc/src/pulse_audio.dart';

const _sources = '[{"name":"mic16","sample_specification":"float32le 1ch '
    '16000Hz","description":"USB Headset","properties":{"device.bus":"usb"}}]';
const _sinks = '[{"name":"spk","sample_specification":"float32le 2ch '
    '48000Hz","description":"Speakers","properties":{}}]';

void main() {
  test('linux, nothing picked: the facts are those of the server defaults',
      () async {
    final reader = AudioFactsReader(
      platform: () => lk.PlatformType.linux,
      pulse: PulseAudio(
        run: (args) async => ProcessResult(
          0,
          0,
          switch (args.last) {
            'get-default-source' => 'mic16\n',
            'get-default-sink' => 'spk\n',
            'sources' => _sources,
            'sinks' => _sinks,
            _ => '[]',
          },
          '',
        ),
      ),
    );

    final found = await reader.read();

    expect(found.input?.rate, 16000);
    expect(found.input?.kind, AudioKind.usb);
    expect(found.output?.rate, 48000);
  });
}
