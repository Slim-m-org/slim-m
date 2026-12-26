// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A sound started again before the last one ended. In a browser the pause
/// makes the pending `play()` fail with an `AbortError`, which is expected.
library;

import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' show AppLog, LogLevel, LogRecord, LogSink;
import 'package:slimm_app/src/audio/notification_sound.dart';

/// The browsers' own words.
const _interrupted = {
  'chrome':
      'AbortError: The play() request was interrupted by a call to pause(). '
      'https://goo.gl/LdLk22',
  'firefox':
      'AbortError: The fetching process for the media resource was aborted by '
      "the user agent at the user's request.",
  'safari': 'AbortError: The operation was aborted.',
};

final _browserError = RegExp('AbortError|NotSupportedError');

class _BrowserPlayer implements AudioPlayer {
  _BrowserPlayer([this.says = '']);

  final String says;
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
    pending?.completeError(says);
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

  /// Only what a browser player said: a bundled run shares the log with
  /// earlier files, whose last lines may still arrive.
  Iterable<LogRecord> get loud => records.where(
    (r) =>
        r.level.index >= LogLevel.warning.index &&
        _browserError.hasMatch('${r.error}'),
  );
}

void main() {
  late _Records log;
  setUp(() => AppLog.install(log = _Records()));
  tearDown(() => AppLog.install(null));

  for (final (loops, browserName) in [
    for (final name in _interrupted.keys) ...[(false, name), (true, name)],
  ]) {
    final sound = loops ? 'loop' : 'chime';
    test('restarting a $sound in $browserName raises no error', () async {
      final browser = _BrowserPlayer(_interrupted[browserName]!);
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
