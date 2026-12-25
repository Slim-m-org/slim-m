// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A sound started again before the last one ended. In a browser the pause
/// makes the pending `play()` fail with an `AbortError`, which is expected.
library;

import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show AppLog, LogLevel, LogRecord, LogSink;
import 'package:slimm_app/src/audio/notification_sound.dart';

/// The browser's own words, as Chrome says them.
const _interrupted =
    'AbortError: The play() request was interrupted by a call to pause(). '
    'https://goo.gl/LdLk22';

class _BrowserPlayer implements AudioPlayer {
  Completer<void>? pending;

  @override
  Future<void> play(
    Source source, {
    double? volume,
    double? balance,
    AudioContext? ctx,
    Duration? position,
    PlayerMode? mode,
  }) => (pending = Completer<void>()).future;

  @override
  Future<void> stop() async {
    pending?.completeError(_interrupted);
    pending = null;
  }

  @override
  Future<void> setReleaseMode(ReleaseMode releaseMode) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Records implements LogSink {
  final records = <LogRecord>[];

  @override
  void write(LogRecord record) => records.add(record);

  Iterable<LogRecord> get loud =>
      records.where((r) => r.level.index >= LogLevel.warning.index);
}

void main() {
  late _Records log;
  setUp(() => AppLog.install(log = _Records()));
  tearDown(() => AppLog.install(null));

  for (final loops in [false, true]) {
    test('restarting a ${loops ? 'loop' : 'chime'} raises no error', () async {
      final browser = _BrowserPlayer();
      final player = AudioPlayersSoundPlayer(createPlayer: () => browser);
      Future<void> start() => loops
          ? player.loop(NotificationSound.callRing)
          : player.play(NotificationSound.mention);

      final first = start();
      await pumpEventQueue();
      final second = start();

      await expectLater(first, completes);
      await pumpEventQueue();
      browser.pending!.complete();
      await expectLater(second, completes);
      expect(log.loud, isEmpty);
    });
  }

  test('another error is logged', () async {
    final browser = _BrowserPlayer();
    final player = AudioPlayersSoundPlayer(createPlayer: () => browser);

    final playing = player.play(NotificationSound.mention);
    await pumpEventQueue();
    browser.pending!.completeError('NotSupportedError: no supported source');

    await expectLater(playing, completes);
    expect(log.loud.single.error, contains('NotSupportedError'));
  });
}
