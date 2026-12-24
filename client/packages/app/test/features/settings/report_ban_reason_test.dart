// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A ban made from a report keeps the report's reason, so the removals list can say why.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/action_labels.dart';
import 'package:slimm_app/src/permissions.dart';

import '../../support/async_wait.dart';
import 'report_card_harness.dart';

void main() {
  testWidgets('a ban from a report sends the reason it was filed with', (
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
          reason: 'spam in every channel',
        ),
      ],
      profiles: const {'u-1': 'Ada', 'u-2': 'Bo'},
      permissions: Perm.banMembers | Perm.manageMessages,
    );

    await tester.tap(find.text(ActionLabels.banFromSpace));
    await pumpFrames(tester);
    await tester.tap(find.text('Ban'));
    await pumpFrames(tester);

    final removal = harness.calls.singleWhere(
      (c) => c.path == '/members/u-1/removal',
    );
    expect(
      (jsonDecode(removal.body) as Map)['reason'],
      'spam in every channel',
    );
  });
}
