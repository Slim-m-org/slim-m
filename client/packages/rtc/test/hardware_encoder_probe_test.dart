// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The native hardware encoder probe: its answer, its cache, and its log line.
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show AppLog, LogRecord, LogSink;
import 'package:slimm_rtc/src/hardware_encoder_probe.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ChannelHardwareEncoderProbe', () {
    const channel = MethodChannel('slimm/hardware_encoder');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('a missing plugin is unavailable', () async {
      final r = await ChannelHardwareEncoderProbe().probe();
      expect(r.status, HardwareEncoderStatus.unavailable);
    });

    test('an error is unavailable', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'boom'),
      );
      final r = await ChannelHardwareEncoderProbe().probe();
      expect(r.status, HardwareEncoderStatus.unavailable);
    });

    test('reads the answer and caches it for the run', () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls++;
        expect(call.method, 'probe');
        return {'available': true, 'name': 'NVENC'};
      });
      final probe = ChannelHardwareEncoderProbe();
      final r = await probe.probe();
      await probe.probe();
      expect(r.status, HardwareEncoderStatus.available);
      expect(r.name, 'NVENC');
      expect(calls, 1);
    });

    group('logs the first answer of the run', () {
      late List<LogRecord> records;
      setUp(() {
        records = [];
        AppLog.install(_Records(records));
        // Earlier tests logged with no sink; install replays those.
        records.clear();
        ChannelHardwareEncoderProbe.resetLogged();
      });
      tearDown(() {
        AppLog.install(null);
        ChannelHardwareEncoderProbe.resetLogged();
      });

      List<String> lines() => [
            for (final r in records)
              if (r.message.startsWith('Hardware video encoder'))
                '${r.level.name} ${r.tag} '
                    '${r.message.replaceAll(RegExp(r'took \d+ ms'), 'took N ms')}',
          ];

      test('names the encoder it found', () async {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => {'available': true, 'name': 'MediaFoundation H.264'},
        );
        await ChannelHardwareEncoderProbe().probe();
        expect(lines(), [
          'info voice Hardware video encoder: MediaFoundation H.264 '
              '(probe took N ms)',
        ]);
      });

      test('says none when there is no encoder or no plugin', () async {
        await ChannelHardwareEncoderProbe().probe();
        expect(lines(), [
          'info voice Hardware video encoder: none (probe took N ms)',
        ]);
      });

      test('once per run, not once per session', () async {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => {'available': true, 'name': 'NVENC'},
        );
        await ChannelHardwareEncoderProbe().probe();
        await ChannelHardwareEncoderProbe().probe();
        expect(lines(), hasLength(1));
      });
    });

    test('available without a name is unavailable', () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'available': true, 'name': ''},
      );
      final r = await ChannelHardwareEncoderProbe().probe();
      expect(r.status, HardwareEncoderStatus.unavailable);
    });
  });
}

class _Records implements LogSink {
  _Records(this.records);

  final List<LogRecord> records;

  @override
  void write(LogRecord record) => records.add(record);
}
