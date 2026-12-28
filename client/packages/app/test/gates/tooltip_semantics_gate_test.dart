// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Showing any tooltip on the channel, DM and module list pages leaves no node outside
/// the reader's tree; see docs/design/screen-reader-tree.md for what one such node costs.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_design_system/design_system.dart';

import '../support/platform_tree_faults.dart';
import '../support/surface_registry.dart';
import '../ui_snapshot_support.dart';

const _pages = ['channel', 'dm', 'admin-dock'];

void main() {
  setUpAll(loadRealFonts);

  for (final page in _pages) {
    testWidgets('every tooltip on $page keeps the tree whole', (tester) async {
      tester.view.physicalSize = viewports['desktop']!;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final handle = tester.ensureSemantics();

      final fixture = await fixtureContainer();
      try {
        final route = snapshotSurfaces[page]!.route;
        final router = fixtureRouter(route);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: fixture.container,
            child: MaterialApp.router(
              debugShowCheckedModeBanner: false,
              theme: buildTheme(Brightness.dark, AppTokens.dark),
              routerConfig: router,
              builder: appChromeBuilder,
            ),
          ),
        );
        if (isModalFixtureRoute(route)) {
          await tester.pump();
          unawaited(router.push(route));
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 350));

        final tooltips = [
          for (final element in tester.allElements)
            if (element case StatefulElement(state: final TooltipState tooltip))
              tooltip,
        ];
        expect(tooltips, isNotEmpty);
        for (final tooltip in tooltips) {
          if (!tooltip.mounted || !tooltip.ensureTooltipVisible()) continue;
          for (var frame = 0; frame < 3; frame++) {
            await tester.pump(const Duration(milliseconds: 80));
            expect(
              platformTreeFaults(tester),
              isEmpty,
              reason: 'the tooltip "${tooltip.widget.message}"',
            );
          }
          Tooltip.dismissAllToolTips();
          await tester.pump(const Duration(milliseconds: 300));
        }
        expect(tester.takeException(), isNull);
      } finally {
        handle.dispose();
        await teardownFixture(tester, fixture.container, fixture.db);
      }
    });
  }
}
