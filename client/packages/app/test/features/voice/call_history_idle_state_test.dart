// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The idle voice pane tells one story (device audit, 2026-12-08): the call on
/// show is not listed again under "Earlier", a live call is not offered as a
/// rejoin to someone who was never in it, and a finished call is not rejoined.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart' as api;

import 'call_history_idle_harness.dart';

Finder _row(int startedAt) =>
    find.byKey(ValueKey('call-history-row-$startedAt'));

api.VoiceCallHistory _history(List<api.VoiceCall> calls) =>
    api.VoiceCallHistory(retentionDays: 30, canvasObjectCount: 0, calls: calls);

void main() {
  final liveStart = historyNow - 8 * historyMin;
  final olderEnd = historyNow - 26 * 60 * historyMin;
  final olderStart = olderEnd - 40 * historyMin;

  group('Earlier in the channel', () {
    testWidgets('leaves out the call that is live now', (tester) async {
      await pumpHistoryIdle(
        tester,
        history: _history([
          historyCall(liveStart, null),
          historyCall(olderStart, olderEnd),
        ]),
        roster: const ['kiki'],
      );
      expect(find.text('This call'), findsOneWidget);
      expect(_row(olderStart), findsOneWidget);
      expect(_row(liveStart), findsNothing);
    });

    testWidgets('leaves out the last call already on show', (tester) async {
      final prevEnd = olderStart - 60 * historyMin;
      final prevStart = prevEnd - 30 * historyMin;
      await pumpHistoryIdle(
        tester,
        history: _history([
          historyCall(olderStart, olderEnd),
          historyCall(prevStart, prevEnd),
        ]),
      );
      expect(find.text('Last call'), findsOneWidget);
      expect(_row(olderStart), findsNothing);
      expect(_row(prevStart), findsOneWidget);
    });

    testWidgets('has no section when no other call exists', (tester) async {
      await pumpHistoryIdle(
        tester,
        history: _history([historyCall(liveStart, null)]),
        roster: const ['kiki'],
      );
      expect(find.textContaining('Earlier in'), findsNothing);
    });
  });

  group('a live call you were not in', () {
    testWidgets('names no last call while someone is in the room', (
      tester,
    ) async {
      // The roster can list a call before the history has caught up with it.
      await pumpHistoryIdle(
        tester,
        history: _history([historyCall(olderStart, olderEnd)]),
        roster: const ['kiki'],
      );
      expect(find.text('Kiki is here'), findsOneWidget);
      expect(find.textContaining('last call'), findsNothing);
    });

    testWidgets('reads as one state: who is here and a plain Join', (
      tester,
    ) async {
      await pumpHistoryIdle(
        tester,
        history: _history([
          historyCall(liveStart, null),
          historyCall(olderStart, olderEnd),
        ]),
        roster: const ['kiki'],
        recap: historyRecap(callEnded: true, endedAt: olderEnd),
      );
      expect(find.text('Kiki is here'), findsOneWidget);
      expect(find.text('Join muted'), findsOneWidget);
      expect(find.text('Rejoin muted'), findsNothing);
      expect(find.text('Rejoin'), findsNothing);
      expect(find.text('Call ended'), findsNothing, reason: 'a stale recap');
      expect(find.textContaining('last call'), findsNothing);
    });

    testWidgets('keeps Rejoin when you left a call that is still going', (
      tester,
    ) async {
      await pumpHistoryIdle(
        tester,
        history: _history([historyCall(liveStart, null)]),
        roster: const ['kiki'],
        recap: historyRecap(callEnded: false, endedAt: historyNow - historyMin),
      );
      expect(find.text('You left the call'), findsOneWidget);
      expect(find.text('Rejoin muted'), findsOneWidget);
    });
  });
}
