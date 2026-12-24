// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A ban made from a report sends only what the moderator types, never the reporter's words.
library;

import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/action_labels.dart';
import 'package:slimm_app/src/permissions.dart';

import '../../support/async_wait.dart';
import 'report_card_harness.dart';

void main() {
  for (final typed in ['', 'spam in every channel']) {
    testWidgets('a ban from a report sends "$typed" as its reason', (
      tester,
    ) async {
      final harness = await pumpReports(
        tester,
        reports: [
          reportJson(
            id: 'r1',
            subjectKind: 'user',
            subjectId: 'u-1',
            reporterId: 'u-2',
            reason: 'what the reporter wrote',
          ),
        ],
        profiles: const {'u-1': 'Ada', 'u-2': 'Bo'},
        permissions: Perm.banMembers | Perm.manageMessages,
      );

      await tester.tap(find.text(ActionLabels.banFromSpace));
      await pumpFrames(tester);
      expect(
        find.text('Others who can ban, and bots, can read this reason.'),
        findsOneWidget,
      );
      if (typed.isNotEmpty) {
        await tester.enterText(find.bySubtype<EditableText>().last, typed);
      }
      await tester.tap(find.text('Ban'));
      await pumpFrames(tester);

      final removal = harness.calls.singleWhere(
        (c) => c.path == '/members/u-1/removal',
      );
      expect(
        (jsonDecode(removal.body) as Map)['reason'],
        typed.isEmpty ? null : typed,
      );
    });
  }
}
