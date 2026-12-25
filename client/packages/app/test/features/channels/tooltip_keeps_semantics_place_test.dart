// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A tooltip never moves the shell to another place in the semantics tree.
///
/// The browser drops the focus of an element that is moved, so on the web Tab
/// went back to the top of the rail at every button whose tooltip came up.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_design_system/design_system.dart';

import '../../support/surface_registry.dart';
import '../../ui_snapshot_support.dart';

/// The nodes above the one labelled [label], nearest first.
List<int> _placeOf(WidgetTester tester, String label) => [
  for (
    SemanticsNode? node = tester
        .getSemantics(find.bySemanticsLabel(label))
        .parent;
    node != null;
    node = node.parent
  )
    node.id,
];

void main() {
  setUpAll(loadRealFonts);

  // The rail is on the app's own navigator, the header on the shell's.
  for (final button in ['Notes', 'Pinned messages']) {
    testWidgets('focus on $button shows its tooltip and moves nothing', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = viewports['desktop']!;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final fixture = await fixtureContainer();
      await withFixtureTeardown(tester, fixture, () async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: fixture.container,
            child: MaterialApp.router(
              debugShowCheckedModeBanner: false,
              theme: buildTheme(Brightness.dark, AppTokens.dark),
              routerConfig: fixtureRouter(snapshotSurfaces['channel']!.route),
              builder: appChromeBuilder,
            ),
          ),
        );
        await tester.pump();
        for (var i = 0; i < 3; i++) {
          await tester.pump(const Duration(milliseconds: 350));
        }
        final before = _placeOf(tester, button);

        final tooltip = find.textContaining(button, findRichText: true);
        expect(tooltip, findsNothing);
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(
          () => FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic,
        );
        for (var i = 0; i < 60 && tooltip.evaluate().isEmpty; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(tooltip, findsOneWidget);
        expect(_placeOf(tester, button), before);
      });
      semantics.dispose();
    });
  }
}
