// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The banner that says app lock turned itself off, shown outside Settings.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/src/features/settings/widgets/app_lock_notice_banner_host.dart';
import 'package:slimm_app/src/providers/app_lock_preference.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

Future<ProviderContainer> _pump(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  final container = ProviderContainer(
    overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: const AppLockNoticeBannerHost(child: Text('the app')),
      ),
    ),
  );
  return container;
}

void main() {
  testWidgets('says nothing until the lock gave up', (tester) async {
    await _pump(tester);

    expect(find.byKey(const Key('app-lock-notice-text')), findsNothing);
    expect(find.text('the app'), findsOneWidget);
  });

  testWidgets('shows the sentence and Dismiss clears it', (tester) async {
    final container = await _pump(tester);
    container.read(appLockNoScreenLockNoticeProvider.notifier).state = true;
    await tester.pump();

    expect(find.text(appLockGaveUpMessage), findsOneWidget);

    await tester.tap(find.byKey(const Key('app-lock-notice-dismiss')));
    await tester.pump();

    expect(container.read(appLockNoScreenLockNoticeProvider), isFalse);
    expect(find.text(appLockGaveUpMessage), findsNothing);
  });
}
