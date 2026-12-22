// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picking from a long-press menu, or closing a popover, must not bring back a keyboard the user hid,
/// under the app's own chrome, whether it is a phone sheet or the overlay a wider layout uses.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/widgets/anchored_popover_or_sheet.dart';
import 'package:slimm_app/src/widgets/context_menu_region.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

Future<void> _pump(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [keyStoreProvider.overrideWithValue(InMemoryKeyStore())],
      child: AppTouchTargets(
        enabled: true,
        child: MaterialApp(
          builder: appChromeBuilder,
          theme: buildTheme(
            Brightness.dark,
            AppTokens.dark,
          ).copyWith(platform: TargetPlatform.android),
          home: Scaffold(
            body: Column(
              children: [
                const TextField(key: Key('field')),
                ContextMenuRegion(
                  itemsBuilder: (context, close) => [
                    AppMenuItem(label: 'Pick', onTap: close),
                  ],
                  child: const SizedBox(
                    width: 200,
                    height: 60,
                    child: Text('row'),
                  ),
                ),
                Builder(
                  builder: (context) => TextButton(
                    onPressed: () => showAnchoredPopoverOrSheet<void>(
                      context,
                      popoverBuilder: (_) => const Text('popover'),
                    ),
                    child: const Text('anchor'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('field')));
  await tester.pump();
  tester.view.viewInsets = const FakeViewPadding(bottom: 300);
  await tester.pump();
  tester.testTextInput.hide();
  tester.view.viewInsets = FakeViewPadding.zero;
  await tester.pump();
}

Future<void> _pickFromMenu(WidgetTester tester) async {
  await tester.longPress(find.text('row'));
  await tester.pump(const Duration(milliseconds: 500));
  await tester.tap(find.text('Pick'));
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  for (final width in [390.0, 1000.0]) {
    testWidgets('a hidden keyboard stays hidden after a pick at $width wide', (
      tester,
    ) async {
      await _pump(tester, width);
      expect(tester.testTextInput.isVisible, isFalse);

      await _pickFromMenu(tester);

      expect(find.text('Pick'), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets(
      'a hidden keyboard stays hidden after a popover at $width wide',
      (tester) async {
        await _pump(tester, width);

        await tester.tap(find.text('anchor'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('popover'), findsOneWidget);
        await tester.tapAt(const Offset(380, 300));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(find.text('popover'), findsNothing);
        expect(tester.testTextInput.isVisible, isFalse);
      },
    );
  }
}
