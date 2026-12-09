// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call record's own figures (device audit, 2026-12-08): the details after
/// a hang-up are the call that just ended, a long name keeps its moment to one
/// line, and a wrong device clock does not stretch a call that is still going.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;

import 'call_history_idle_harness.dart';

api.VoiceCallHistory _history(List<api.VoiceCall> calls, {int offsetMs = 0}) =>
    api.VoiceCallHistory(
      retentionDays: 30,
      canvasObjectCount: 0,
      calls: calls,
      serverClockOffsetMs: offsetMs,
    );

void main() {
  testWidgets('a long name keeps its moment to one line', (tester) async {
    final start = historyNow - 90 * historyMin;
    final call = api.VoiceCall(
      startedAt: start,
      endedAt: start + 60 * historyMin,
      canvas: const [],
      events: [
        historyEvent(start, 'kiki', api.VoiceCallEventKind.joined),
        historyEvent(
          start + 10 * historyMin,
          'long',
          api.VoiceCallEventKind.joined,
        ),
        historyEvent(
          start + 60 * historyMin,
          'kiki',
          api.VoiceCallEventKind.left,
        ),
        historyEvent(
          start + 60 * historyMin,
          'long',
          api.VoiceCallEventKind.left,
        ),
      ],
    );
    await pumpHistoryIdle(tester, history: _history([call]), width: 520);
    final short = tester.getSize(find.text('Kiki started the call'));
    final long = tester.getSize(find.textContaining('Bartholomew').last);
    expect(long.height, short.height, reason: 'one line, not four');
  });

  testWidgets('a device clock 3 hours ahead does not stretch a live call', (
    tester,
  ) async {
    final live = historyCall(historyNow - 7 * historyMin, null);
    await pumpHistoryIdle(
      tester,
      history: _history([live], offsetMs: -3 * 60 * historyMin),
      deviceNow: historyNow + 3 * 60 * historyMin,
      roster: const ['kiki'],
    );
    expect(find.textContaining('7 min'), findsOneWidget);
    expect(find.textContaining('3 h'), findsNothing);
  });

  testWidgets('the live call axis ends on now whatever the device clock', (
    tester,
  ) async {
    final live = historyCall(historyNow - 7 * historyMin, null);
    await pumpHistoryIdle(
      tester,
      history: _history([live], offsetMs: 3 * 60 * historyMin),
      deviceNow: historyNow - 3 * 60 * historyMin,
      roster: const ['kiki'],
    );
    expect(find.textContaining('7 min'), findsOneWidget);
    expect(find.textContaining('today'), findsOneWidget);
  });
}
