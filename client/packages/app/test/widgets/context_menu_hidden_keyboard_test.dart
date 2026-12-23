// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Picking from a long-press or anchored menu, or closing a popover or emoji picker, must not bring back a keyboard the user hid,
/// under the app's own chrome, whether it is a phone sheet or the overlay a wider layout uses.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:slimm_app/main.dart' show appChromeBuilder;
import 'package:slimm_app/src/features/emoji/widgets/emoji_picker.dart';
import 'package:slimm_app/src/providers/admin_providers.dart';
import 'package:slimm_app/src/providers/providers.dart';
import 'package:slimm_app/src/widgets/anchored_menu.dart';
import 'package:slimm_app/src/widgets/animated_menu_portal.dart';
import 'package:slimm_app/src/widgets/anchored_popover_or_sheet.dart';
import 'package:slimm_app/src/widgets/context_menu_region.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/testing.dart';

Future<void> _pump(WidgetTester tester, double width) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final menu = AnimatedMenuController();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        keyStoreProvider.overrideWithValue(InMemoryKeyStore()),
        customEmojiProvider.overrideWith((ref) => const []),
      ],
      child: AppTouchTargets(
        enabled: true,
        child: MaterialApp(
          builder: appChromeBuilder,
          navigatorObservers: [HiddenKeyboardObserver()],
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
                AnchoredMenu(
                  controller: menu,
                  menu: AppMenu(
                    children: [AppMenuItem(label: 'Attach', onTap: menu.hide)],
                  ),
                  child: TextButton(
                    onPressed: menu.show,
                    child: const Text('more'),
                  ),
                ),
                EmojiPickerButton(
                  onSelect: (_) {},
                  triggerBuilder: (context, toggle) =>
                      TextButton(onPressed: toggle, child: const Text('emoji')),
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
  setUp(() => SharedPreferences.setMockInitialValues({}));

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
      'a hidden keyboard stays hidden after an anchored menu at $width wide',
      (tester) async {
        await _pump(tester, width);

        await tester.tap(find.text('more'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.tap(find.text('Attach'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(find.text('Attach'), findsNothing);
        expect(tester.testTextInput.isVisible, isFalse);
      },
    );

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

    testWidgets(
      'a hidden keyboard stays hidden after the emoji picker at $width wide',
      (tester) async {
        await _pump(tester, width);

        await tester.tap(find.text('emoji'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Search emoji'), findsOneWidget);
        // Above the sheet, beside the anchored panel, and clear of the field.
        await tester.tapAt(Offset(width - 10, 350));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(find.text('Search emoji'), findsNothing);
        expect(tester.testTextInput.isVisible, isFalse);
      },
    );
  }
}
