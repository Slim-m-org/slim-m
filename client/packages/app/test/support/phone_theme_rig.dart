// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The real shell on a phone with a status bar and a home indicator, wearing
/// one theme with its picture decoded.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/settings/providers/resolved_theme.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_design_system/design_system.dart';

import '../snapshots/ui_snapshot_themes_fixture.dart';
import '../ui_snapshot_support.dart';

const phoneSize = Size(390, 844);
const phoneTopInset = 47.0;
const phoneBottomInset = 34.0;

typedef PhoneRig = ({ProviderContainer container, GoRouter router});

/// Runs [body] on [route] with [slot] worn, and takes the shell down after.
Future<void> onPhone(
  WidgetTester tester,
  ThemeSlot slot,
  String route,
  Future<void> Function(PhoneRig rig) body, {
  List<Override> overrides = const [],
  Size size = phoneSize,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  const insets = FakeViewPadding(top: phoneTopInset, bottom: phoneBottomInset);
  tester.view.padding = insets;
  tester.view.viewPadding = insets;
  addTearDown(tester.view.reset);
  final fixture = await fixtureContainer(
    extraOverrides: [
      ...themesFixture(selection: wearing(slot)),
      ...overrides,
    ],
  );
  await withFixtureTeardown(tester, fixture, () async {
    final router = fixtureRouter(route);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: fixture.container,
        child: AppPointerInput(
          initial: AppPointerKind.touch,
          child: RepaintBoundary(
            key: snapshotBoundary,
            child: Consumer(
              builder: (context, ref, _) {
                final worn = ref.watch(wornThemeProvider);
                final shown = worn.showing(slot.brightness);
                return MaterialApp.router(
                  debugShowCheckedModeBanner: false,
                  theme: buildTheme(shown.brightness, shown.tokens),
                  routerConfig: router,
                  builder: appChromeBuilder,
                );
              },
            ),
          ),
        ),
      ),
    );
    if (isModalFixtureRoute(route)) {
      await tester.pump();
      unawaited(router.push(route));
    }
    await settlePhone(tester);
    await body((container: fixture.container, router: router));
  });
}

/// Past every entrance, with the pictures decoded.
Future<void> settlePhone(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await decodePictures(tester);
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 350));
}
