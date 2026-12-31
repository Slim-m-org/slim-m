// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The History tab beside the open-reports queue, exercised through the real
/// page of Space settings: switching tabs shows the other feed without disturbing
/// the one left behind. `moderation_history_controller_test.dart` covers the
/// controller's own cursor, permission-refusal and live-update behavior in
/// isolation; this is the one place that proves the tab itself is wired to
/// it.
library;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/providers/space_settings_access.dart';
import 'package:slimm_app/src/features/settings/screens/space/space_pages_frame.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_panes.dart';
import 'package:slimm_app/src/permissions.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/routing/space_panes.dart';

import '../settings/report_card_harness.dart';

String _auditJson(String id) =>
    '{"kind":"audit_log","id":"$id","actor_id":"mod-1",'
    '"subject_id":"user-1","action":"remove","reason":null,'
    '"until":null,"created_at":0}';

class _ReportsPage extends ConsumerWidget {
  const _ReportsPage();

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsPanesScaffold(
    title: 'Space settings',
    backTooltip: 'Back',
    backFallback: '/',
    initialPaneId: SpacePane.reports,
    groups: [
      SettingsPaneGroup(
        panes: reportsPage(SpaceAccess(ref.watch(myPermissionsProvider)), ref),
      ),
    ],
  );
}

void main() {
  testWidgets(
    'switching to History shows its own feed without touching the open '
    'queue',
    (tester) async {
      await pumpReports(
        tester,
        reports: [],
        history: [_auditJson('a1')],
        profiles: {'mod-1': 'Mod One', 'user-1': 'Some User'},
        screen: const _ReportsPage(),
        overrides: [
          myPermissionsProvider.overrideWithValue(Perm.manageMessages),
        ],
      );

      expect(find.text('The queue is empty'), findsOneWidget);
      expect(find.text('Some User'), findsNothing);

      await tester.tap(find.text('History'));
      await tester.pumpAndSettle();

      expect(
        find.text('Some User'),
        findsOneWidget,
        reason: 'the audit entry\'s subject, once its History tab is shown',
      );
      expect(find.text('The queue is empty'), findsNothing);

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(
        find.text('The queue is empty'),
        findsOneWidget,
        reason:
            'switching back must not have lost the open queue\'s own '
            'state',
      );
    },
  );
  testWidgets(
    'a history-only holder gets the History feed with no Open tab and no '
    'queue request',
    (tester) async {
      final h = await pumpReports(
        tester,
        reports: [],
        history: [_auditJson('a1')],
        profiles: {'mod-1': 'Mod One', 'user-1': 'Some User'},
        permissions: Perm.viewModerationHistory,
        screen: const _ReportsPage(),
        overrides: [
          myPermissionsProvider.overrideWithValue(Perm.viewModerationHistory),
        ],
      );

      expect(find.text('Some User'), findsOneWidget);
      expect(find.text('Open'), findsNothing);
      expect(h.calls.any((c) => c.path == '/reports'), isFalse);
    },
  );
}
