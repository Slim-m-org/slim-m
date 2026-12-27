// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// `appReadyProvider`'s own gate: [SlimMApp] shows the startup screen while
/// it is false and swaps to the real app once it flips true - main.dart's
/// own async-bootstrap sequencing, checked without ever calling `main()`.
library;

import 'package:flutter/material.dart'
    show Brightness, Color, Router, SizedBox, Theme;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/main.dart';
import 'package:slimm_app/src/features/auth/screens/onboarding_screen.dart';
import 'package:slimm_app/src/desktop/startup_screen.dart';
import 'package:slimm_app/src/features/settings/providers/theme_selection.dart';
import 'package:slimm_app/src/features/settings/providers/theme_slot.dart';
import 'package:slimm_app/src/features/settings/providers/theme_source.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/widgets/mobile_boot_gate.dart';
import 'package:slimm_design_system/design_system.dart'
    show AppMotion, AppTokens, ThemeDocument;
import 'package:slimm_platform/testing.dart';

ProviderContainer _container() {
  final container = ProviderContainer(
    overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('defaults to ready, matching every existing test that never '
      'touches this provider', (tester) async {
    final container = _container();

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const SlimMApp()),
    );
    await tester.pumpAndSettle();

    expect(find.byType(StartupScreen), findsNothing);
    expect(find.byType(OnboardingScreen), findsOneWidget);
  });

  testWidgets('shows the startup screen while not ready, and swaps to the '
      'real app once it is', (tester) async {
    final container = _container();
    container.read(appReadyProvider.notifier).state = false;

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const SlimMApp()),
    );
    await tester.pump();

    expect(find.byType(StartupScreen), findsOneWidget);

    container.read(appReadyProvider.notifier).state = true;
    await tester.pumpAndSettle();

    expect(find.byType(StartupScreen), findsNothing);
  });

  testWidgets('the startup screen shows startupStatusProvider\'s live value, '
      'the seam a future update-progress flow reuses', (tester) async {
    final container = _container();
    container.read(appReadyProvider.notifier).state = false;
    container.read(startupStatusProvider.notifier).state = 'Connecting';

    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const SlimMApp()),
    );
    await tester.pump();

    expect(find.text('Connecting'), findsOneWidget);

    container.read(startupStatusProvider.notifier).state = 'Downloading update';
    await tester.pump();

    expect(find.text('Downloading update'), findsOneWidget);
  });

  testWidgets('a phone shows the lattice splash while not ready, and no '
      'second splash exists', (tester) async {
    final container = _container();
    container.read(appReadyProvider.notifier).state = false;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SlimMApp(isDesktopOverride: false),
      ),
    );
    await tester.pump();

    expect(find.byType(StartupScreen), findsOneWidget);
  });

  testWidgets('a signed-in phone keeps the same splash up until the first '
      'catch-up lands, then fades into the app built beneath it', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
    );
    container
        .read(sessionProvider)
        .adopt(
          const TokenPair(
            userId: 'u',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 1 << 50,
          ),
        );

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SlimMApp(isDesktopOverride: false),
      ),
    );
    await tester.pump();
    expect(find.byType(StartupScreen), findsOneWidget);

    expect(
      find.byType(Router<Object>),
      findsOneWidget,
      reason: 'the app builds under the splash, so it is drawn when revealed',
    );

    container.read(initialSyncCompleteProvider.notifier).state = true;
    await tester.pump();
    expect(
      find.byType(StartupScreen),
      findsOneWidget,
      reason: 'the splash fades out over the app rather than cutting',
    );
    await tester.pump(AppMotion.slow + AppMotion.fast);
    await tester.pump();
    expect(find.byType(StartupScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });

  testWidgets('a signed-out phone is not held past bootstrap', (tester) async {
    final container = _container();

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SlimMApp(isDesktopOverride: false),
      ),
    );
    await tester.pump();

    expect(find.byType(StartupScreen), findsNothing);
  });

  testWidgets('signing in after a signed-out launch never swaps the app for '
      'the splash', (tester) async {
    final container = ProviderContainer(
      overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SlimMApp(isDesktopOverride: false),
      ),
    );
    await tester.pump();

    container
        .read(sessionProvider)
        .adopt(
          const TokenPair(
            userId: 'u',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 1 << 50,
          ),
        );
    await tester.pump();

    expect(find.byType(StartupScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });

  testWidgets('a sign-out and sign-in after the first sync does not bring '
      'the splash back', (tester) async {
    final container = ProviderContainer(
      overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
    );
    container
        .read(sessionProvider)
        .adopt(
          const TokenPair(
            userId: 'u',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 1 << 50,
          ),
        );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SlimMApp(isDesktopOverride: false),
      ),
    );
    container.read(initialSyncCompleteProvider.notifier).state = true;
    await _pastFade(tester);
    expect(find.byType(StartupScreen), findsNothing);

    container.invalidate(initialSyncCompleteProvider);
    await _pastFade(tester);

    expect(find.byType(StartupScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });

  testWidgets('a sign-out before the first sync spends the cover, so signing '
      'back in does not bring the splash back', (tester) async {
    const tokens = TokenPair(
      userId: 'u',
      accessToken: 'a',
      refreshToken: 'r',
      accessExpiresAt: 1 << 50,
    );
    final container = ProviderContainer(
      overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
    );
    container.read(sessionProvider).adopt(tokens);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SlimMApp(isDesktopOverride: false),
      ),
    );
    await tester.pump();
    expect(find.byType(StartupScreen), findsOneWidget);

    container.read(sessionProvider).adopt(null);
    // The router stays up under the cover now, and a sign-in the very next frame is no real user.
    await _pastFade(tester);
    container.read(sessionProvider).adopt(tokens);
    await _pastFade(tester);

    expect(find.byType(StartupScreen), findsNothing);
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });

  testWidgets('a phone whose first catch-up neither lands nor fails is asked '
      'about it instead of holding the splash for good', (tester) async {
    final container = ProviderContainer(
      overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
    );
    container
        .read(sessionProvider)
        .adopt(
          const TokenPair(
            userId: 'u',
            accessToken: 'a',
            refreshToken: 'r',
            accessExpiresAt: 1 << 50,
          ),
        );
    container.read(startupStatusProvider.notifier).state = 'Connecting';
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const SlimMApp(isDesktopOverride: false),
      ),
    );
    await tester.pump();
    expect(find.text('Still connecting'), findsNothing);

    await tester.pump(bootSplashPatience);
    await tester.pump();
    expect(find.text('Still connecting'), findsOneWidget);

    await tester.tap(find.text('Open anyway'));
    await _pastFade(tester);
    expect(find.text('Still connecting'), findsNothing);
    expect(find.text('Connecting'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  });

  for (final (host, desktop) in [('phone', false), ('desktop', true)]) {
    for (final system in Brightness.values) {
      testWidgets('the splash on a $host paints the ${system.name} tokens '
          'under a ${system.name} system theme', (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = system;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final container = _splashing();

        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: SlimMApp(isDesktopOverride: desktop),
          ),
        );
        await tester.pump();

        expect(
          _splashSurface(tester),
          system == Brightness.light
              ? AppTokens.light.surfaceRaised
              : AppTokens.dark.surfaceRaised,
        );
      });
    }
  }

  for (final (choice, system, expected) in [
    (AppThemeChoice.light, Brightness.dark, AppTokens.light.surfaceRaised),
    (AppThemeChoice.dark, Brightness.light, AppTokens.dark.surfaceRaised),
    (
      AppThemeChoice.trueBlack,
      Brightness.light,
      AppTokens.trueBlack.surfaceRaised,
    ),
  ]) {
    testWidgets('a splash under a ${system.name} system starts there and '
        'switches to the stored ${choice.name} theme once it loads', (
      tester,
    ) async {
      tester.platformDispatcher.platformBrightnessTestValue = system;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final container = _splashing();
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const SlimMApp(isDesktopOverride: false),
        ),
      );
      await tester.pump();
      expect(_splashBrightness(tester), system);

      await container
          .read(themeSelectionProvider.notifier)
          .pick(
            ThemeSlot(source: BuiltInThemeSource(choice)),
            replacingDefault: true,
          );
      await tester.pump();

      expect(_splashSurface(tester), expected);
    });
  }

  for (final (name, keep)
      in <(String, Future<void> Function(ProviderContainer))>[
        (
          'Space default',
          (c) => c.read(spaceDefaultSlotProvider.notifier).set(_paper),
        ),
        (
          'own',
          (c) => c
              .read(themeSelectionProvider.notifier)
              .pick(_paper, replacingDefault: true),
        ),
      ]) {
    testWidgets('a splash under a dark system paints the stored light '
        '$name theme the app opens in', (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      final container = _splashing();
      await keep(container);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const SlimMApp(isDesktopOverride: false),
        ),
      );
      await tester.pump();

      expect(_splashBrightness(tester), Brightness.light);
      expect(_splashSurface(tester), _paperDocument.tokens.surfaceRaised);
    });
  }
}

final _paper = ThemeSlot(
  source: const MineThemeSource('paper'),
  document: _paperDocument,
);

final _paperDocument = ThemeDocument.of(
  AppTokens.light.copyWith(surfaceRaised: const Color(0xFFFFF8E7)),
  name: 'Paper',
  author: '',
  base: 'light',
  brightness: Brightness.light,
);

ProviderContainer _splashing() {
  final container = _container();
  container.read(appReadyProvider.notifier).state = false;
  container.read(startupStatusProvider.notifier).state = 'Connecting';
  return container;
}

Brightness _splashBrightness(WidgetTester tester) =>
    Theme.of(tester.element(find.text('Connecting'))).brightness;

Color _splashSurface(WidgetTester tester) => Theme.of(
  tester.element(find.text('Connecting')),
).extension<AppTokens>()!.surfaceRaised;

Future<void> _pastFade(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(AppMotion.slow + AppMotion.fast);
  await tester.pump();
}
