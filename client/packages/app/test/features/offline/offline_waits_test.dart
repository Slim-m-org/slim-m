// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a silent server's answers are waited for with: one short line, never
/// a claim about what was not asked, and no spinner without end.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/channels/widgets/channel_rail.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../support/offline_world.dart';

const _desktop = Size(1280, 800);
const _searchLine = 'Search needs a connection.';

Future<void> _pass(WidgetTester tester, Duration time) async {
  await tester.pump(time);
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _search(WidgetTester tester, String text) async {
  await tester.tap(
    find.descendant(
      of: find.byKey(ChannelRail.surfaceKey),
      matching: find.text('Search'),
    ),
  );
  await _pass(tester, const Duration(milliseconds: 500));
  await tester.enterText(find.byKey(const Key('command-palette-input')), text);
  await _pass(tester, const Duration(milliseconds: 500));
}

void main() {
  testWidgets('a silent server gets a line for search, not "No matches."', (
    tester,
  ) async {
    final app = OfflineApp(OfflineServer());
    await app.boot(tester, size: _desktop);
    await _pass(tester, const Duration(seconds: 1));
    await _search(tester, 'zebra');
    expect(find.text('No matches.'), findsNothing);

    await _pass(tester, const Duration(seconds: 5));
    expect(find.text(_searchLine), findsOneWidget);
    expect(find.text('No matches.'), findsNothing);

    // Past the request's own limit.
    for (var i = 0; i < 13; i++) {
      await _pass(tester, const Duration(seconds: 10));
    }
    expect(find.text(_searchLine), findsOneWidget);
    expect(find.text('Search failed.'), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is AppSpinner && w.size == AppSpinnerSize.lg,
      ),
      findsNothing,
    );
    await app.close(tester);
  });

  testWidgets('local rows stand, with the line under them', (tester) async {
    final app = OfflineApp(OfflineServer());
    await app.boot(tester, size: _desktop);
    await _pass(tester, const Duration(seconds: 1));
    await _search(tester, 'random');
    expect(find.text(_searchLine), findsNothing);

    await _pass(tester, const Duration(seconds: 5));
    expect(find.text(_searchLine), findsOneWidget);
    await app.close(tester);
  });
}
