// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Confirming the exported data key from the alert that asks for it, in Storage.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/screens/admin/server_health_pane.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/mid_flight_capture.dart';
import '../../ui_snapshot_support.dart';
import 'alerts_harness.dart';

const _field = Key('data-key-checksum');
const _confirm = Key('data-key-confirm');

Map<String, dynamic> _volumeAlert() => alertJson(
  kind: 'data_key',
  subject: 'volume',
  detail:
      'The data key is stored only in the data volume, so losing the volume '
      'loses every secret sealed with it.',
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 10));
  }
}

Future<void> _pump(
  WidgetTester tester,
  FakeServer server, {
  Size size = const Size(390, 1500),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final container = server.container(permissions: manageServerBit);
  addTearDown(container.dispose);
  addTearDown(server.events.close);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: RepaintBoundary(
        key: snapshotBoundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          home: const Scaffold(
            body: SingleChildScrollView(child: ServerHealthPane()),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
}

Future<void> _type(WidgetTester tester, String checksum) async {
  await tester.ensureVisible(find.byKey(_field));
  await tester.enterText(find.byKey(_field), checksum);
  await tester.pump();
  await tester.ensureVisible(find.byKey(_confirm));
  await tester.tap(find.byKey(_confirm));
  await _settle(tester);
}

void main() {
  setUpAll(loadRealFonts);

  testWidgets('the right checksum clears the alert', (tester) async {
    final server = FakeServer()..alerts = [_volumeAlert()];
    await _pump(tester, server);

    await _type(tester, 'a1b2-c3d4');

    expect(server.requests, contains('POST /space/data-key/confirm'));
    expect(find.byKey(_field), findsNothing);
    expect(
      find.byKey(const Key('admin-alert-recovered-data_key-volume')),
      findsOneWidget,
    );
  });

  testWidgets('a wrong checksum says so under the field', (tester) async {
    final server = FakeServer()..alerts = [_volumeAlert()];
    await _pump(tester, server);

    await _type(tester, '0000-0000');

    expect(
      find.descendant(
        of: find.byKey(_field),
        matching: find.textContaining('not the checksum'),
      ),
      findsOneWidget,
    );

    await tester.enterText(find.byKey(_field), '0');
    await tester.pump();
    expect(find.textContaining('not the checksum'), findsNothing);
  });

  testWidgets('a failed request says so and keeps what was typed', (
    tester,
  ) async {
    final server = FakeServer()
      ..alerts = [_volumeAlert()]
      ..dataKeyFails = true;
    await _pump(tester, server);

    await _type(tester, '9f8e-7d6c');

    expect(find.byKey(const Key('data-key-confirm-error')), findsOneWidget);
    expect(find.text('9f8e-7d6c'), findsOneWidget);
  });

  testWidgets('other alerts ask for no checksum', (tester) async {
    final server = FakeServer()
      ..alerts = [
        alertJson(),
        alertJson(kind: 'data_key', subject: 'stale_file'),
        {..._volumeAlert(), 'resolved_at': 1700000100000},
      ];
    await _pump(tester, server);

    expect(find.byKey(_field), findsNothing);
  });

  const viewports = {'phone': Size(390, 1500), 'desktop': Size(1440, 1100)};
  for (final viewport in viewports.entries) {
    testWidgets('the checksum field at ${viewport.key} fits', (tester) async {
      final server = FakeServer()..alerts = [_volumeAlert()];
      await _pump(tester, server, size: viewport.value);
      await _type(tester, '0000-0000');

      final name = 'data-key-confirm-${viewport.key}';
      await expectSettled(tester, name);
      expect(tester.takeException(), isNull);
      await writeSnapshot(tester, name);
    });
  }
}
