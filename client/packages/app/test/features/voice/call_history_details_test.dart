// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The call record's own figures (device audit, 2026-12-08): the details after
/// a hang-up are the call that just ended, a long name keeps its moment to one
/// line, and a wrong device clock does not stretch a call that is still going.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_app/src/features/voice/providers/voice_call_history.dart';
import 'package:slimm_app/src/features/voice/screens/voice_idle/call_details_sections.dart';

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

  testWidgets('picking an older call keeps the running one out of Earlier', (
    tester,
  ) async {
    final live = historyCall(historyNow - 7 * historyMin, null);
    final older = historyCall(
      historyNow - 90 * historyMin,
      historyNow - 80 * historyMin,
    );
    final oldest = historyCall(
      historyNow - 200 * historyMin,
      historyNow - 190 * historyMin,
    );
    await pumpHistoryIdle(
      tester,
      history: _history([live, older, oldest]),
      roster: const ['kiki'],
    );
    Finder row(api.VoiceCall call) =>
        find.byKey(ValueKey('call-history-row-${call.startedAt}'));
    expect(find.byKey(callRunningBoxKey), findsNothing);

    await tester.tap(row(older));
    await tester.pump();

    final running = tester.getRect(find.byKey(callRunningBoxKey));
    final earlier = tester.getRect(find.byKey(callEarlierBoxKey));
    expect(running.contains(tester.getCenter(row(live))), isTrue);
    expect(earlier.contains(tester.getCenter(row(oldest))), isTrue);
    expect(running.bottom, lessThan(earlier.top));
  });

  testWidgets(
    'a running call that ends moves to Earlier while the page is open',
    (tester) async {
      final start = historyNow - 7 * historyMin;
      final older = historyCall(
        historyNow - 90 * historyMin,
        historyNow - 80 * historyMin,
      );
      final calls = [historyCall(start, null), older];
      final container = await pumpHistoryIdle(tester, history: _history(calls));
      final row = find.byKey(ValueKey('call-history-row-$start'));
      await tester.tap(
        find.byKey(ValueKey('call-history-row-${older.startedAt}')),
      );
      await tester.pump();
      expect(
        find.descendant(of: find.byKey(callRunningBoxKey), matching: row),
        findsOneWidget,
      );

      calls[0] = historyCall(start, historyNow);
      container.invalidate(voiceCallHistoryProvider('voice-1'));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(callRunningBoxKey), findsNothing);
      expect(
        find.descendant(of: find.byKey(callEarlierBoxKey), matching: row),
        findsOneWidget,
      );
    },
  );
}
