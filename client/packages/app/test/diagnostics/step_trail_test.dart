// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The steps a report is replayed from, and the lines that head it.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_api/api.dart' show LogTag;
import 'package:slimm_app/src/diagnostics/debug_log.dart';
import 'package:slimm_app/src/diagnostics/last_run.dart';
import 'package:slimm_app/src/diagnostics/report_header.dart';
import 'package:slimm_app/src/diagnostics/step_trail.dart';
import 'package:slimm_app/src/features/voice/providers/voice_state.dart';
import 'package:slimm_platform/platform.dart' show TabFlag;
import 'package:slimm_rtc/rtc.dart' show VoiceSessionState;

void main() {
  test('steps keep their order and only a repeat in a row folds', () {
    final log = DebugLog();
    for (final step in ['screen a', 'screen b', 'screen a', 'screen a']) {
      log.step(step);
    }
    expect(log.state.reversed.map((e) => '${e.message}/${e.count}'), [
      'screen a/1',
      'screen b/1',
      'screen a/2',
    ]);
  });

  test('a busy session keeps the newest steps and every failure', () {
    final log = DebugLog()..record('sync', 'broke');
    for (var i = 0; i < DebugLog.maxSteps * 3; i++) {
      log.step('step $i');
    }
    final steps = log.state.where((e) => e.source == LogTag.step).toList();
    expect(steps, hasLength(DebugLog.maxSteps));
    expect(steps.first.message, 'step ${DebugLog.maxSteps * 3 - 1}');
    expect(log.state.map((e) => e.message), contains('broke'));
  });

  test('a report names the day once, then times', () {
    final log = DebugLog()..step('screen /channels');
    final lines = log.asReport().split('\n');
    expect(lines.first, matches(r'^-- \d{4}-\d{2}-\d{2} --$'));
    expect(lines.last, contains('[step]  screen /channels'));
  });

  test('the call is stepped by what changed', () {
    const idle = VoiceState();
    const inCall = VoiceState(
      channelId: 'secret-channel',
      state: VoiceSessionState.connected,
    );
    expect(callSteps(idle, inCall), ['call: connected']);
    expect(callSteps(inCall, inCall.copyWith(microphoneEnabled: false)), [
      'call: mic off',
    ]);
    expect(callSteps(inCall, idle), ['call: left']);
    expect(describeCall(inCall), 'in a call, mic on, camera off, sharing off');
    expect(describeCall(null), 'not in a call');
  });

  test('the report head carries time, zone and state', () {
    expect(
      reportTime(
        DateTime(2026, 12, 27, 14, 3, 1),
        offset: const Duration(hours: -3, minutes: -30),
        zone: 'NST',
      ),
      '2026-12-27 14:03:01 UTC-03:30 (NST)',
    );
    final head = reportHeader(
      sentAt: DateTime(2026, 12, 27),
      appVersion: '0.1.0+1',
      system: 'Firefox 145 on Linux',
      window: (width: 390, height: 844, pixelRatio: 3, textScale: 1),
      call: 'not in a call',
      lastRunEndedOnScreen: true,
    );
    expect(head, contains('Window: 390x844 at 3.00x, text 1.00x\n'));
    expect(head, contains('Last run: ended while on screen\n'));
    expect(head, endsWith('\n\n'));
  });

  group('the mark of the last run', () {
    tearDown(LastRun.reset);

    Future<bool?> nextRunSees(List<AppLifecycleState> states) async {
      SharedPreferences.setMockInitialValues({});
      final binding = TestWidgetsFlutterBinding.ensureInitialized();
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await LastRun.watch();
      states.forEach(binding.handleAppLifecycleStateChanged);
      await Future<void>.delayed(Duration.zero);
      LastRun.reset();
      await LastRun.watch();
      return LastRun.endedOnScreen;
    }

    test('an app that dies on screen is noticed', () async {
      expect(await nextRunSees([]), isTrue);
    });

    test('one that left the screen first is not', () async {
      expect(await nextRunSees([AppLifecycleState.inactive]), isFalse);
    });

    test('a tab reads and writes its own mark only', () async {
      SharedPreferences.setMockInitialValues({'last_run.on_screen': true});
      TestWidgetsFlutterBinding.ensureInitialized()
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final tab = _Tab();
      await LastRun.watch(tab: tab);
      expect(LastRun.endedOnScreen, isFalse);
      expect(tab.value, isTrue);
    });

    test('a deliberate quit is not', () async {
      SharedPreferences.setMockInitialValues({});
      TestWidgetsFlutterBinding.ensureInitialized()
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await LastRun.watch();
      await LastRun.closed();
      LastRun.reset();
      await LastRun.watch();
      expect(LastRun.endedOnScreen, isFalse);
    });
  });
}

class _Tab implements TabFlag {
  bool value = false;

  @override
  bool read() => value;

  @override
  void write(bool next) => value = next;
}
