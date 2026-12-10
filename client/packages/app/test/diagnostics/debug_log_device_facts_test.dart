// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A copied log still says what device it came from after the ring has
/// dropped the startup lines.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/diagnostics/debug_log.dart';

void main() {
  setUp(DebugLog.forgetDeviceFacts);
  tearDown(() {
    AppLog.install(null);
    DebugLog.forgetDeviceFacts();
  });

  DebugLog started({int capacity = 5}) {
    final log = DebugLog(capacity: capacity);
    AppLog.install(log);
    AppLog.info(LogTag.platform, 'Running: slim-m 0.149.3 on windows 10.0');
    AppLog.info(LogTag.platform, 'Graphics adapters: NVIDIA GeForce RTX 3060');
    AppLog.info(LogTag.voice, 'Hardware video encoder: none (probe took 3 ms)');
    return log;
  }

  test('facts the ring dropped head the report, in a fixed order', () {
    final log = started();
    for (var i = 0; i < 20; i++) {
      AppLog.warning(LogTag.net, 'later record $i');
    }
    expect(log.state.any((e) => e.message.startsWith('Running:')), isFalse);

    final lines = log.asReport().split('\n');
    expect(lines[0], contains('Running: slim-m 0.149.3 on windows 10.0'));
    expect(lines[1], contains('Graphics adapters: NVIDIA GeForce RTX 3060'));
    expect(lines[2], contains('Hardware video encoder: none'));
    expect(lines.last, contains('later record 19'));
  });

  test('a fact still in the log is not repeated', () {
    final log = started(capacity: 50);
    final report = log.asReport();
    expect('Graphics adapters:'.allMatches(report), hasLength(1));
    expect('Running:'.allMatches(report), hasLength(1));
  });

  test('a filtered report keeps the facts the filter hid', () {
    final log = started(capacity: 50);
    AppLog.error(LogTag.net, 'the one error');
    final report = log.asReport(
      log.state.where((e) => e.level == LogLevel.error),
    );
    expect(report, contains('Graphics adapters: NVIDIA GeForce RTX 3060'));
    expect(report.split('\n').last, contains('the one error'));
  });

  test('a newer answer replaces the older one', () {
    final log = started();
    AppLog.info(
      LogTag.voice,
      'Hardware video encoder: NVENC (probe took 90 ms)',
    );
    for (var i = 0; i < 20; i++) {
      AppLog.warning(LogTag.net, 'later record $i');
    }
    final report = log.asReport();
    expect(report, contains('Hardware video encoder: NVENC'));
    expect(report, isNot(contains('Hardware video encoder: none')));
  });

  test("another account's log on the same device has the facts too", () {
    started();
    final other = DebugLog();
    expect(other.asReport(), contains('Graphics adapters:'));
  });
}
