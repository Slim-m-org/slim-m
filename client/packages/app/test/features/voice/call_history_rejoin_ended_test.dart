// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A call that ended with nobody left in it is not "yet" empty and is not
/// rejoined: the screen says it ended and offers a new call (device audit,
/// 2026-12-08).
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/features/voice/providers/call_recap.dart';
import 'package:slimm_app/src/features/voice/providers/voice_roster.dart';
import 'package:slimm_app/src/features/voice/screens/voice_join_preview.dart';
import 'package:slimm_design_system/design_system.dart';

CallRecap _recap({required bool everyoneLeft}) {
  final start = DateTime(2026, 12, 8, 20, 30);
  return CallRecap(
    channelId: 'channel-1',
    startedAt: start,
    endedAt: start.add(const Duration(minutes: 7)),
    sharedScreen: false,
    others: [
      CallParticipantActivity(
        identity: 'user-2',
        name: 'Alice',
        joinedAt: start,
        leftAt: everyoneLeft ? start.add(const Duration(minutes: 6)) : null,
      ),
    ],
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required CallRecap recap,
  List<VoiceRosterParticipant> roster = const [],
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        voiceRosterProvider.overrideWith(
          (ref, channelId) => Stream.value(roster),
        ),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: VoiceRejoinScreen(
            channelId: 'channel-1',
            isDm: true,
            canRetry: true,
            onRetry: () {},
            recap: recap,
          ),
        ),
      ),
    ),
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  testWidgets('a finished, empty call says it ended and offers Call again', (
    tester,
  ) async {
    await _pump(tester, recap: _recap(everyoneLeft: true));
    expect(find.text('The call ended.'), findsOneWidget);
    expect(find.text('Call again'), findsOneWidget);
    expect(find.text('Nobody is in this call yet.'), findsNothing);
    expect(find.text('Rejoin call'), findsNothing);
  });

  testWidgets('a call everyone has since left reads as ended too', (
    tester,
  ) async {
    await _pump(tester, recap: _recap(everyoneLeft: false));
    expect(find.text('The call ended.'), findsOneWidget);
    expect(find.text('Call again'), findsOneWidget);
  });

  testWidgets('a call that others stayed in is still rejoined', (tester) async {
    await _pump(
      tester,
      recap: _recap(everyoneLeft: false),
      roster: const [
        VoiceRosterParticipant(userId: 'user-2', displayName: 'Alice'),
      ],
    );
    expect(find.text('Rejoin call'), findsOneWidget);
    expect(find.text('Call again'), findsNothing);
    expect(find.text('The call ended.'), findsNothing);
  });
}
