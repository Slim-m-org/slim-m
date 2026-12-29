// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A start that throws early still ends in a window that can be moved and closed.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/main.dart';
import 'package:slimm_app/src/desktop/desktop_chrome.dart';
import 'package:slimm_app/src/desktop/desktop_window_shell.dart';
import 'package:slimm_app/src/features/accounts/providers/account_providers.dart';
import 'package:slimm_app/src/providers/app_lock_controller.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/providers/startup_restores.dart';
import 'package:slimm_app/src/providers/sync_controller.dart';
import 'package:slimm_app/src/providers/web_session.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

import 'support/desktop_shell_fixture.dart';

void main() {
  var broke = false;
  Never fail(String step) {
    broke = true;
    throw StateError(step);
  }

  for (final (step, returning, broken) in <(String, bool, Override)>[
    // Only a returning install reads its sign-ins back.
    (
      'the session restore',
      true,
      accountHostProvider.overrideWith((ref) => fail('restore')),
    ),
    (
      'the page server',
      false,
      webPageProvider.overrideWith((ref) => fail('p')),
    ),
    (
      'the app lock',
      false,
      appLockControllerProvider.overrideWith((ref) => fail('lock')),
    ),
    (
      'the account services',
      false,
      syncControllerProvider.overrideWith((ref) => fail('sync')),
    ),
  ]) {
    testWidgets('the title bar is there after $step threw', (tester) async {
      broke = false;
      // Restoring the voice choices subscribes to a plugin no test has.
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('FlutterWebRTC.Event'),
        (_) async => null,
      );
      SharedPreferences.setMockInitialValues({hasLaunchedBeforeKey: returning});
      final shell = shellFor(null);
      await shell.lockSplashChrome();
      final container = ProviderContainer(
        overrides: [
          keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
          desktopWindowShellProvider.overrideWithValue(shell),
          broken,
        ],
      );

      await tester.runAsync(
        () => runStartupStep(
          container,
          'startup',
          () => runBootstrapSequence(container, shell),
        ),
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildTheme(Brightness.dark, AppTokens.dark),
            builder: (context, child) => DesktopChrome(child: child!),
            home: const SizedBox.expand(),
          ),
        ),
      );

      expect(broke, isTrue, reason: 'the step was reached');
      expect(find.text('slim-m'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      container.dispose();
    });
  }
}
