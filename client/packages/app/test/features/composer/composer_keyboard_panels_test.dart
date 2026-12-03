// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The composer's emoji and GIF pickers on a phone open in the keyboard's
/// space rather than as a sheet (desktop-vs-mobile.md rule 3: width decides),
/// and at desktop width stay the anchored popover.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_panel_dock.dart';
import 'package:slimm_app/src/features/composer/widgets/composer_picker_switch.dart';

import '../../composer_picker_api.dart';
import 'composer_harness.dart';

const _frameKey = Key('composer-panel-frame');

Finder get _field => find.byWidgetPredicate((w) => w is EditableText);

void main() {
  late TextEditingController controller;
  late Sends sends;

  setUp(() {
    controller = TextEditingController();
    sends = Sends();
  });
  tearDown(() => controller.dispose());

  Future<void> pumpAt(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      composerHarness(
        controller: controller,
        sends: sends,
        platform: TargetPlatform.iOS,
        apiBuilder: pickerApi(gifSearchEnabled: true),
      ),
    );
    await tester.pump();
  }

  testWidgets('on a phone the smile opens a panel, not a sheet', (
    tester,
  ) async {
    await pumpAt(tester, const Size(390, 844));

    await tester.tap(emojiButton);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(_frameKey), findsOneWidget);
    expect(find.text('Search emoji'), findsNothing);
    expect(find.byKey(ComposerPickerSwitch.gifKey), findsOneWidget);
    expect(
      tester.getBottomLeft(find.byKey(_frameKey)).dy,
      closeTo(844, 0.5),
      reason: 'the panel sits where the keyboard was',
    );
  });

  testWidgets('the tabs inside the panel switch between emoji and GIFs', (
    tester,
  ) async {
    await pumpAt(tester, const Size(390, 844));
    await tester.tap(emojiButton);
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byKey(ComposerPickerSwitch.gifKey));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Search GIFs'), findsOneWidget);
    expect(find.byKey(_frameKey), findsOneWidget);

    await tester.tap(find.byKey(ComposerPickerSwitch.emojiKey));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Search GIFs'), findsNothing);
  });

  testWidgets('the smile toggles back to the keyboard and closes the panel', (
    tester,
  ) async {
    await pumpAt(tester, const Size(390, 844));
    await tester.tap(emojiButton);
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.bySemanticsLabel('Show keyboard'));
    await tester.pump();
    await tester.pump(composerPanelKeyboardWait);

    expect(find.byKey(_frameKey), findsNothing);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  testWidgets('a /gif on a phone opens the GIF panel with its search focused', (
    tester,
  ) async {
    await pumpAt(tester, const Size(390, 844));
    await tester.enterText(_field, '/gif cats');
    await tester.pump();

    await tester.tap(sendButton);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(_frameKey), findsOneWidget);
    expect(find.text('Search GIFs'), findsOneWidget);
    expect(find.text('Search emoji'), findsNothing);
  });

  testWidgets('at desktop width the smile is still the anchored popover', (
    tester,
  ) async {
    await pumpAt(tester, const Size(1000, 700));

    await tester.tap(emojiButton);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Search emoji'), findsOneWidget);
    expect(find.byKey(_frameKey), findsNothing);
  });

  testWidgets('at desktop width /gif is still the popover', (tester) async {
    await pumpAt(tester, const Size(1000, 700));
    await tester.enterText(_field, '/gif');
    await tester.pump();

    await tester.tap(sendButton);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Search GIFs'), findsOneWidget);
    expect(find.byKey(_frameKey), findsNothing);
  });
}
