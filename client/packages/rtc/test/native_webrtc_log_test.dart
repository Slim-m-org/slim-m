// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// libwebrtc's own warnings reach the debug log on desktop, and a looping one
/// cannot flood it.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logger/logger.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_rtc/src/native_webrtc_log.dart';

class _Records implements LogSink {
  final records = <LogRecord>[];

  @override
  void write(LogRecord record) => records.add(record);
}

void main() {
  group('NativeLogLimiter', () {
    late DateTime now;
    late List<String> lines;
    late NativeLogLimiter limiter;

    setUp(() {
      now = DateTime(2026, 12, 8, 12);
      lines = [];
      limiter = NativeLogLimiter(
        write: lines.add,
        clock: () => now,
        perMinute: 5,
        perMessage: 2,
      );
    });

    test('prefixes each message and drops the plugin prefix and newline', () {
      limiter.add('webrtc: WMF H.264 encoder is not used: no adapter\n');
      expect(lines, ['webrtc: WMF H.264 encoder is not used: no adapter']);
    });

    test('drops the uninitialised filler Windows error lookups leave', () {
      limiter.add(
        'webrtc: (audio_device_core_win.cc:4217): Error details: '
        '${'ꪪ' * 250}\n',
      );
      expect(lines, [
        'webrtc: (audio_device_core_win.cc:4217): Error details:',
      ]);
    });

    test('ignores blank messages', () {
      limiter.add('webrtc:  \n');
      expect(lines, isEmpty);
    });

    test('caps one repeating message but lets a new one through', () {
      for (var i = 0; i < 50; i++) {
        limiter.add('loop');
      }
      limiter.add('WMF H.264 open failed: 0x80004005');
      expect(lines, [
        'webrtc: loop',
        'webrtc: loop',
        'webrtc: WMF H.264 open failed: 0x80004005',
      ]);
    });

    test('caps all messages per minute and reports what it dropped', () {
      for (var i = 0; i < 20; i++) {
        limiter.add('message $i');
      }
      expect(lines, hasLength(5));

      now = now.add(const Duration(minutes: 1));
      limiter.add('after');
      expect(lines.skip(5), [
        'webrtc: 15 more native messages dropped in the last minute',
        'webrtc: after',
      ]);
    });

    test('a quiet minute reports nothing', () {
      limiter.add('one');
      now = now.add(const Duration(minutes: 2));
      limiter.add('two');
      expect(lines, ['webrtc: one', 'webrtc: two']);
    });

    test('cuts a very long message', () {
      limiter.add('x' * 2000);
      expect(lines.single.length, nativeWebrtcLogPrefix.length + 500 + 3);
    });
  });

  group('forwardNativeWebrtcLogs', () {
    late _Records sink;

    setUp(() {
      sink = _Records();
      AppLog.install(sink);
      // Install replays whatever earlier tests logged with no sink.
      sink.records.clear();
      resetNativeWebrtcLogForwarding();
    });

    tearDown(() {
      AppLog.install(null);
      resetNativeWebrtcLogForwarding();
    });

    for (final platform in [
      TargetPlatform.linux,
      TargetPlatform.windows,
      TargetPlatform.macOS,
    ]) {
      test('on ${platform.name} asks for warnings and logs them under voice',
          () {
        final attached = <(Logger, String)>[];
        forwardNativeWebrtcLogs(
          attach: (logger, severity) => attached.add((logger, severity)),
          platform: platform,
          web: false,
        );

        expect(attached.single.$2, 'warning');
        attached.single.$1.i('webrtc: WMF H.264 encoder Intel rejected: busy');
        final record = sink.records.single;
        expect(record.level, LogLevel.warning);
        expect(record.tag, LogTag.voice);
        expect(
            record.message, 'webrtc: WMF H.264 encoder Intel rejected: busy');
      });
    }

    test('attaches once per process', () {
      var calls = 0;
      void attach(Logger _, String __) => calls++;
      forwardNativeWebrtcLogs(
          attach: attach, platform: TargetPlatform.linux, web: false);
      forwardNativeWebrtcLogs(
          attach: attach, platform: TargetPlatform.linux, web: false);
      expect(calls, 1);
    });

    test('does nothing on mobile or web', () {
      var calls = 0;
      void attach(Logger _, String __) => calls++;
      forwardNativeWebrtcLogs(
          attach: attach, platform: TargetPlatform.android, web: false);
      forwardNativeWebrtcLogs(
          attach: attach, platform: TargetPlatform.iOS, web: false);
      forwardNativeWebrtcLogs(
          attach: attach, platform: TargetPlatform.linux, web: true);
      expect(calls, 0);
    });

    test('a failing hook is logged, not thrown', () {
      forwardNativeWebrtcLogs(
        attach: (_, __) => throw StateError('no plugin'),
        platform: TargetPlatform.windows,
        web: false,
      );
      expect(
          sink.records.single.message, contains('forward native WebRTC logs'));
    });
  });
}
