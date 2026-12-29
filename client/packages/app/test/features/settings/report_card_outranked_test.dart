// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A report about a member the viewer does not outrank: the server refuses
/// every act on them, so the card offers none, as the member card does not.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/action_labels.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/role_ladder.dart';

import 'report_card_harness.dart';

const _mine = Perm.manageMessages | Perm.kickMembers | Perm.banMembers;

Future<void> _pump(
  WidgetTester tester, {
  required int topPosition,
}) => pumpReports(
  tester,
  reports: [reportJson(id: 'r1', subjectKind: 'user', subjectId: 'boss')],
  profiles: const {'boss': 'Boss'},
  permissions: _mine,
  overrides: [
    roleLadderProvider.overrideWithValue(
      // The card's profile carries no role, so only an unranked viewer is not above it.
      RoleLadder(
        permissions: _mine,
        topPosition: topPosition < 0 ? null : topPosition,
      ),
    ),
  ],
);

void main() {
  testWidgets('a member ranked below can be banned and timed out', (
    tester,
  ) async {
    await _pump(tester, topPosition: 3);
    expect(find.text(ActionLabels.banFromSpace), findsOneWidget);
    expect(find.text('Time out for...'), findsWidgets);

    // The one ban confirm, so a report says what the member card says.
    await tester.tap(find.text(ActionLabels.banFromSpace));
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('lose their private threads'), findsOneWidget);
  });

  testWidgets('a member not ranked below is not offered a ban or a timeout', (
    tester,
  ) async {
    await _pump(tester, topPosition: -1);
    expect(find.textContaining('Boss'), findsWidgets);
    expect(find.text(ActionLabels.banFromSpace), findsNothing);
    expect(find.text('Time out for...'), findsNothing);
  });
}
