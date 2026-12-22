// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The badge that says a moderator muted or deafened somebody in calls.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/widgets/member_voice_silence_badge.dart';
import 'package:slimm_design_system/design_system.dart';

void main() {
  Future<void> show(WidgetTester tester, Widget badge) => tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      home: Scaffold(body: badge),
    ),
  );

  testWidgets('a moderator lifts it from the badge', (tester) async {
    var lifted = 0;
    await show(
      tester,
      MemberVoiceSilenceBadge(
        muted: true,
        deafened: true,
        onLift: () => lifted++,
      ),
    );
    expect(find.text('Muted and deafened in every call'), findsOneWidget);
    await tester.tap(find.text('Lift'));
    expect(lifted, 1);
  });

  testWidgets('anybody else only reads it', (tester) async {
    await show(
      tester,
      const MemberVoiceSilenceBadge(muted: true, deafened: false),
    );
    expect(find.text('Muted in every call'), findsOneWidget);
    expect(find.text('Lift'), findsNothing);
  });
}
