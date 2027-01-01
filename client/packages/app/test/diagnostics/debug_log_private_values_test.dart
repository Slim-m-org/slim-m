// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Values an error carries with it stay out of the log and the report.
library;

import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/diagnostics/debug_log.dart';
import 'package:slimm_app/src/diagnostics/debug_log_persistence.dart';
import 'package:slimm_app/src/diagnostics/debug_log_submission.dart';
import 'package:slimm_data/data.dart';

/// What a real failed write throws, with [values] bound to the statement.
Future<Object> _failedWrite(List<Object?> values) async {
  final db = SlimmDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  await db.customStatement('CREATE TABLE t (a TEXT UNIQUE)');
  const insert = 'INSERT INTO t (a) VALUES (?)';
  await db.customStatement(insert, values);
  try {
    await db.customStatement(insert, values);
  } on Object catch (error) {
    return error;
  }
  throw StateError('the second write was accepted');
}

DebugLog _installed() {
  final log = DebugLog();
  AppLog.install(log);
  addTearDown(() => AppLog.install(null));
  return log;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a failed write is logged without the values it carried', () async {
    final error = await _failedWrite(['zzfirst line\nzzsecond line']);
    expect('$error', contains('zzsecond'));
    final log = _installed();

    AppLog.error(LogTag.data, 'Could not save', error: error);
    AppLog.error(LogTag.data, 'wrapped: $error');

    expect(log.asReport(), contains('Could not save'));
    expect(log.asReport(), isNot(contains('zz')));
    expect(debugLogSubmission(log.asReport()), isNot(contains('zz')));
  });

  test('a saved entry loses them too, and the next entry is kept', () {
    final log = DebugLog();
    addTearDown(log.dispose);
    for (final e in decodeEvents(
      '[{"v":2,"at":"2026-12-01T10:00:01.000","level":"info","tag":"step",'
      '"message":"screen /channels","detail":null,"context":{},"count":1},'
      '{"v":2,"at":"2026-12-01T10:00:00.000","level":"error","tag":"data",'
      '"message":"a","detail":"SqliteException(19): x, parameters: zzone\\nzztwo",'
      '"context":{},"count":1}]',
    ).reversed) {
      log.write(
        LogRecord(
          at: e.at,
          level: e.level,
          tag: e.source,
          message: e.message,
          error: e.detail,
        ),
      );
    }
    final report = debugLogSubmission(log.asReport());
    expect(report, isNot(contains('zz')));
    expect(report, contains('screen /channels'));
  });

  test('a platform error keeps its code and message, not its details', () {
    final log = _installed();
    AppLog.error(
      LogTag.media,
      'no camera',
      error: PlatformException(
        code: 'unavailable',
        message: 'no device',
        details: 'zzdetails',
      ),
    );
    expect(log.asReport(), contains('unavailable, no device'));
    expect(log.asReport(), isNot(contains('zz')));
  });

  test('uncaught errors are worded without the text they were reading', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final flutter = FlutterError.onError;
    final platform = PlatformDispatcher.instance.onError;
    addTearDown(() {
      FlutterError.onError = flutter;
      PlatformDispatcher.instance.onError = platform;
      AppLog.install(null);
    });
    FlutterError.onError = (_) {};
    installDiagnostics(container);

    const error = FormatException('Unexpected character', 'zzsource');
    FlutterError.onError!(const FlutterErrorDetails(exception: error));
    PlatformDispatcher.instance.onError!(error, StackTrace.empty);

    final report = container.read(debugLogProvider.notifier).asReport();
    expect(report, contains('Unexpected character'));
    expect(report, isNot(contains('zzsource')));
  });

  test('an older saved entry keeps the first line of a decode error', () {
    final saved = decodeEvents(
      '[{"at":"2026-12-01T10:00:00.000","level":"error","tag":"platform",'
      '"message":"FormatException: Unexpected character\\nzzsource\\n  ^",'
      '"detail":null,"context":{},"count":1}]',
    );
    expect(saved.single.message, 'FormatException: Unexpected character');
  });

  test('an older saved entry loses the device names and ids it held', () {
    const zz = "zzAnna's AirPods";
    final lines = {
      'Audio devices (join): mic "$zz", follows system default; speaker "$zz"':
          'Audio devices',
      'Microphones: $zz | Desk mic': 'Microphones',
      'Switching microphone to $zz for this call only': 'Switching microphone',
      'Could not reopen the microphone on $zz': 'Could not',
      'Microphone $zz is not capturing either': 'Microphone',
      'Microphone fallback to $zz could not be verified': 'Microphone fallback',
      'Microphone fallback worked: $zz': 'Microphone fallback',
      'voice-ns: capture options device={zz-0.0.1}.{zz} webrtc_ns=on aec=on':
          'webrtc_ns=on aec=on',
      'Windows mic effects: {zz-guid} enhancements=on apos=0':
          'Windows mic effects',
    };
    lines.forEach((line, kept) {
      final entry = {
        'v': 2,
        'at': '2026-12-01T10:00:00.000',
        'level': 'info',
        'tag': 'voice',
        'message': line,
        'detail': null,
        'context': <String, Object?>{},
        'count': 1,
      };
      final saved = decodeEvents(jsonEncode([entry])).single;
      expect(saved.message, isNot(contains('zz')), reason: line);
      expect(saved.message, contains(kept), reason: line);
      final again = decodeEvents(encodeEvents([saved])).single;
      expect(again.message, saved.message);
    });
    // What this version writes is already without names.
    const now = 'Microphones: AirPods | unnamed';
    final event = DiagnosticEvent(
      at: DateTime(2026),
      level: LogLevel.info,
      source: 'voice',
      message: now,
    );
    expect(decodeEvents(encodeEvents([event])).single.message, now);
  });
}
