// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Account and security app-lock toggle: absent on an unsupported platform
/// rather than shown disabled, and actually wired to the preference
/// controller when it is shown.
library;

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/providers/app_lock_controller.dart';
import 'package:slimm_app/src/providers/app_lock_preference.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/features/settings/widgets/app_lock_section.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart';
import 'package:slimm_platform/testing.dart';

/// A real `AppLockWindowChannel` calls an unmocked platform channel, which
/// never resolves inside a `testWidgets` fake-async zone rather than failing
/// fast the way it does under a plain `test()`; see
/// `app_lock_gate_test.dart`'s own copy of this fake for the full story.
class _NoopAppLockWindowChannel implements AppLockWindowChannel {
  @override
  Future<void> setPrivacyShield(bool enabled) async {}

  @override
  Future<void> releasePrivacyShield() async {}
}

class _Channel implements BiometricAuthChannel {
  _Channel(this.support);

  final BiometricSupport support;

  @override
  Future<BiometricSupport> checkSupport() async => support;

  @override
  Future<BiometricAuthResult> authenticate(String reason) async =>
      BiometricAuthResult.success;
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  bool? supported,
  bool? windows,
  BiometricSupport support = BiometricSupport.supported,
}) async {
  final container = ProviderContainer(
    overrides: [
      keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
      appLockWindowChannelProvider.overrideWithValue(
        _NoopAppLockWindowChannel(),
      ),
      biometricAuthChannelProvider.overrideWithValue(_Channel(support)),
    ],
  );
  addTearDown(container.dispose);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: ListView(
            children: [AppLockSection(supported: supported, windows: windows)],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('renders nothing on an unsupported platform, not a disabled '
      'control', (tester) async {
    await _pump(tester, supported: false);

    expect(find.text('App lock'), findsNothing);
    expect(find.byType(AppToggle), findsNothing);
  });

  testWidgets('renders nothing on this suite\'s own host, which is Linux - '
      'the one platform `local_auth` cannot support', (tester) async {
    await _pump(tester);

    expect(find.text('App lock'), findsNothing);
  });

  testWidgets('on a supported platform, shows the toggle off by default and '
      'wires it to the preference controller', (tester) async {
    final container = await _pump(tester, supported: true);

    expect(find.text('App lock'), findsOneWidget);
    expect(container.read(appLockPreferenceProvider), isFalse);

    await tester.tap(find.byType(AppToggle));
    await tester.pumpAndSettle();

    expect(container.read(appLockPreferenceProvider), isTrue);
  });

  testWidgets('on Windows it names Windows Hello or PIN and has no phones '
      'badge', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, supported: true, windows: true);

    expect(find.text('Require Windows Hello or PIN'), findsOneWidget);
    expect(find.text('PHONES ONLY'), findsNothing);
    expect(find.textContaining('Face ID'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp('Windows Hello or a PIN')),
      findsWidgets,
    );
    handle.dispose();
  });

  testWidgets('on a phone it names Face ID and has no phones badge', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    await _pump(tester, supported: true, windows: false);
    debugDefaultTargetPlatformOverride = null;

    expect(find.text('Require Face ID or fingerprint'), findsOneWidget);
    expect(find.text('PHONES ONLY'), findsNothing);
  });

  testWidgets('on Android it names the fingerprint or screen lock', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await _pump(tester, supported: true, windows: false);
    debugDefaultTargetPlatformOverride = null;

    expect(find.text('Require fingerprint or screen lock'), findsOneWidget);
  });

  testWidgets('without a device screen lock the switch stays off and says '
      'why', (tester) async {
    final container = await _pump(
      tester,
      supported: true,
      support: BiometricSupport.unsupported,
    );

    await tester.tap(find.bySubtype<AppToggle>());
    await tester.pump();
    await tester.pump();

    expect(container.read(appLockPreferenceProvider), isFalse);
    expect(
      find.text('Set a screen lock on this device first.'),
      findsOneWidget,
    );
  });

  testWidgets('on Windows the missing screen lock asks for a PIN', (
    tester,
  ) async {
    await _pump(
      tester,
      supported: true,
      windows: true,
      support: BiometricSupport.unsupported,
    );

    await tester.tap(find.bySubtype<AppToggle>());
    await tester.pump();
    await tester.pump();

    expect(find.text('Set up a Windows PIN first.'), findsOneWidget);
  });

  testWidgets('a failed support check keeps the switch off and says so', (
    tester,
  ) async {
    final container = await _pump(
      tester,
      supported: true,
      support: BiometricSupport.error,
    );

    await tester.tap(find.bySubtype<AppToggle>());
    await tester.pump();
    await tester.pump();

    expect(container.read(appLockPreferenceProvider), isFalse);
    expect(
      find.text('Could not check this device. Try again.'),
      findsOneWidget,
    );
  });

  testWidgets('after the lock gave up for want of a screen lock, the row '
      'says it was turned off', (tester) async {
    final container = await _pump(tester, supported: true);

    container.read(appLockNoScreenLockNoticeProvider.notifier).state = true;
    await tester.pump();

    expect(
      find.text('App lock turned off: this device has no screen lock.'),
      findsOneWidget,
    );
  });

  group('the saved notice that the lock gave up', () {
    Future<ProviderContainer> gaveUp(WidgetTester tester) async {
      final container = await _pump(tester, supported: true);
      container.read(appLockNoScreenLockNoticeProvider.notifier).state = true;
      await tester.pump();
      return container;
    }

    testWidgets('is cleared by turning the lock on again', (tester) async {
      final container = await gaveUp(tester);

      await tester.tap(find.bySubtype<AppToggle>());
      await tester.pump();
      await tester.pump();

      expect(container.read(appLockPreferenceProvider), isTrue);
      expect(container.read(appLockNoScreenLockNoticeProvider), isFalse);
    });

    testWidgets('is cleared by Dismiss on the row', (tester) async {
      final container = await gaveUp(tester);

      await tester.tap(find.text('Dismiss'));
      await tester.pump();

      expect(container.read(appLockNoScreenLockNoticeProvider), isFalse);
      expect(find.textContaining('App lock turned off'), findsNothing);
    });
  });
}
