// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A turned phone takes the two-pane layout by width and keeps touch density
/// by pointer: law 2 of `docs/design/desktop-vs-mobile.md`.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';

const _turnedPhone = Size(956, 440);

Future<void> _withShell(
  WidgetTester tester,
  AppPointerKind pointer,
  Future<void> Function() body,
) async {
  tester.view.physicalSize = _turnedPhone;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer();
  await withFixtureTeardown(tester, fixture, () async {
    await tester.pumpWidget(
      AppPointerInput(
        initial: pointer,
        child: UncontrolledProviderScope(
          container: fixture.container,
          child: MaterialApp.router(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            routerConfig: fixtureRouter('/channels/c-general'),
            builder: appChromeBuilder,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await body();
  });
}

double _rowHeight(WidgetTester tester, String label) => tester
    .getSize(find.byWidgetPredicate((w) => w is AppListRow && w.label == label))
    .height;

void main() {
  setUpAll(loadRealFonts);

  testWidgets('a finger gets touch rows and no keyboard hint', (tester) async {
    await _withShell(tester, AppPointerKind.touch, () async {
      expect(_rowHeight(tester, 'design'), AppSizes.rowTouch);
      expect(find.text('Ctrl'), findsNothing);

      await tester.tap(find.byKey(const Key('rail-search-trigger')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('Esc'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a mouse at the same width gets pointer rows', (tester) async {
    await _withShell(tester, AppPointerKind.mouse, () async {
      expect(_rowHeight(tester, 'design'), AppSizes.rowPointer);
      expect(find.text('Ctrl'), findsOneWidget);
    });
  });
}
