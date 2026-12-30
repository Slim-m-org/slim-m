// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Somebody long here is told once, above the shell, and never in a dialog.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/first_run/providers/first_run_controller.dart';
import 'package:slimm_app/src/features/first_run/widgets/old_messages_hint.dart';
import 'package:slimm_app/src/features/first_run/widgets/old_messages_page.dart';
import 'package:slimm_app/src/features/settings/providers/linked_accounts.dart';
import 'package:slimm_app/src/providers/live_events.dart';
import 'package:slimm_app/src/sync/providers/sync_status.dart';

import '../../support/old_places_server.dart';
import 'first_run_harness.dart';

const _words = 'Some old messages from Discord may be yours.';

Future<FirstRunRig> _show(
  WidgetTester tester,
  OldPlacesServer server, {
  Size size = const Size(1280, 800),
}) => pumpFirstRun(
  tester,
  size: size,
  accountAge: const Duration(days: 40),
  respond: server.answer,
  shell: const OldMessagesHintHost(child: Scaffold(body: Text('shell'))),
  overrides: [
    liveEventsProvider.overrideWithValue(const Stream.empty()),
    initialSyncCompleteProvider.overrideWith((ref) => true),
  ],
);

void main() {
  for (final size in const [Size(1280, 800), Size(390, 844)]) {
    testWidgets('sits above the shell and goes for good at ${size.width}', (
      tester,
    ) async {
      await _show(tester, OldPlacesServer.discord(), size: size);
      expect(find.text(oldMessagesTitle), findsNothing);
      expect(
        tester.getTopLeft(find.text('shell')).dy,
        greaterThan(tester.getBottomLeft(find.text('Dismiss')).dy),
      );
      await tester.tap(find.text('Dismiss'));
      await settle(tester);
      expect(find.text(_words), findsNothing);
      expect(find.text('shell'), findsOneWidget);
    });
  }

  testWidgets('opens the page, which leads back to where they were', (
    tester,
  ) async {
    await _show(tester, OldPlacesServer.discord());
    await tester.tap(find.text('Get them back'));
    await settle(tester);
    expect(find.text(oldMessagesTitle), findsOneWidget);
    expect(find.text('Night Owls'), findsOneWidget);
    await tester.tap(find.text('Not now'));
    await settle(tester);
    expect(find.text(_words), findsNothing);
    expect(find.text('shell'), findsOneWidget);
  });

  testWidgets('goes by itself once an account was linked in the settings', (
    tester,
  ) async {
    final server = OldPlacesServer.discord();
    final rig = await _show(tester, server);
    expect(find.text(_words), findsOneWidget);
    server.link('discord');
    refreshMyLinks(rig.container);
    await settle(tester);
    expect(find.text(_words), findsNothing);
  });

  testWidgets('nothing is said where nothing was copied', (tester) async {
    final rig = await _show(tester, OldPlacesServer([]));
    expect(find.textContaining('old messages'), findsNothing);
    expect(
      rig.container.read(firstRunControllerProvider).hintsOldMessages,
      isFalse,
    );
  });
}
