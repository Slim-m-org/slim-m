// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The theme pages of Appearance on the real settings route: how each is
/// reached, what the link says there, and the way back.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_app/src/features/settings/widgets/appearance_theme_card.dart';
import 'package:slimm_app/src/features/settings/widgets/theme_bar.dart';
import 'package:slimm_app/src/routing/routes.dart';
import 'package:slimm_app/src/routing/settings_pages.dart';
import 'package:slimm_design_system/design_system.dart';

import 'settings_harness.dart';

const _wide = Size(1280, 900);
const _phone = Size(390, 844);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// Scrolls the theme bar to its end and presses the last tile.
Future<void> _openAll(WidgetTester tester) async {
  final all = find.byKey(ThemeBar.allKey);
  await tester.dragUntilVisible(
    all,
    find.byKey(const Key('theme-bar-list')),
    const Offset(-200, 0),
  );
  await _tap(tester, all);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

void main() {
  Future<GoRouter> open(WidgetTester tester, Size size, String start) async {
    GoRouter.optionURLReflectsImperativeAPIs = true;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = settingsContainer(0);
    addTearDown(container.dispose);
    final router = GoRouter(
      initialLocation: '/',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, state) => TextButton(
            onPressed: () => context.push(start),
            child: const Text('open'),
          ),
        ),
        GoRoute(
          path: Routes.personalSettings,
          pageBuilder: personalSettingsPage,
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          theme: buildTheme(Brightness.dark, AppTokens.dark),
          routerConfig: router,
        ),
      ),
    );
    await _settle(tester);
    await _tap(tester, find.text('open'));
    return router;
  }

  String location(GoRouter router) =>
      router.routeInformationProvider.value.uri.toString();

  testWidgets('the All tile opens Themes in the pane and the link says so', (
    tester,
  ) async {
    final router = await open(
      tester,
      _wide,
      Routes.personalSettingsPane('appearance'),
    );

    await _openAll(tester);
    expect(find.byKey(const Key('themes-page-list')), findsOneWidget);
    expect(find.text('Profile'), findsOneWidget, reason: 'the nav stays');
    expect(
      location(router),
      Routes.personalSettingsPage('appearance', 'themes'),
    );

    await _tap(tester, find.byTooltip('Back to Appearance'));
    expect(find.byKey(AppearanceThemeCard.stageKey), findsOneWidget);
    expect(location(router), Routes.personalSettingsPane('appearance'));
  });

  testWidgets('a new-theme link opens the editor above Themes', (tester) async {
    final router = await open(
      tester,
      _phone,
      Routes.personalSettingsPage('appearance', 'new-theme'),
    );
    expect(find.text('New theme'), findsOneWidget);

    await _tap(tester, find.byTooltip('Back'));
    expect(find.byKey(const Key('themes-page-list')), findsOneWidget);
    expect(
      location(router),
      Routes.personalSettingsPage('appearance', 'themes'),
    );

    await _tap(tester, find.byTooltip('Back to Appearance'));
    expect(find.byKey(AppearanceThemeCard.stageKey), findsOneWidget);
  });
}
