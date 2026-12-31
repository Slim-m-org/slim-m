// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:async';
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

  test('in a call the sound server is asked again only after a change',
      () async {
    final events = StreamController<String>.broadcast();
    final asked = <String>[];
    var sources = _sources;
    final reader = AudioFactsReader(
      platform: () => lk.PlatformType.linux,
      pulse: PulseAudio(
        run: (args) async {
          asked.add(args.last);
          return ProcessResult(
            0,
            0,
            switch (args.last) {
              'get-default-source' => 'mic16',
              'sources' => sources,
              _ => '[]',
            },
            '',
          );
        },
        subscribe: () => events.stream,
      ),
    )..follow(on: true);

    await reader.read();
    final once = asked.length;
    await reader.read();
    expect(asked, hasLength(once));

    for (final event in [
      "Event 'new' on source #7",
      "Event 'change' on card #3",
      "Event 'change' on server",
    ]) {
      final before = asked.length;
      events.add(event);
      await pumpEventQueue();
      sources = _sources.replaceFirst('16000', '48000');
      expect((await reader.read()).input?.rate, 48000, reason: event);
      expect(asked.length, greaterThan(before), reason: event);
    }

    for (var i = 0; i < kFactsKeptFor; i++) {
      await reader.read();
    }
    final before = asked.length;
    await reader.read();
    expect(asked.length, greaterThanOrEqualTo(before));
    expect(asked.where((a) => a == 'sources').length, 5,
        reason: 'asked again after a while without any event');

    reader.follow(on: false);
    expect(events.hasListener, isFalse);
  });
}
