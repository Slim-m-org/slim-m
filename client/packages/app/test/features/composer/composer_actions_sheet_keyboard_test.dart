// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The phone composer's + sheet hands the keyboard back after an entry that
/// opens a sheet of its own, the way it did before Photo library had to stop
/// the closing sheet from refocusing the field. A keyboard the person hid first
/// stays hidden, and a field with a hardware keyboard keeps its caret.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'composer_harness.dart';

void main() {
  late TextEditingController controller;
  late Sends sends;

  setUp(() {
    controller = TextEditingController();
    sends = Sends();
  });
  tearDown(() => controller.dispose());

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> keyboard(WidgetTester tester, double height) async {
    tester.view.viewInsets = FakeViewPadding(bottom: height);
    await tester.pump();
  }

  Future<void> focusComposer(
    WidgetTester tester,
    TargetPlatform platform,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      composerHarness(controller: controller, sends: sends, platform: platform),
    );
    await tester.tap(find.byWidgetPredicate((w) => w is EditableText));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
  }

  testWidgets('closing Create a poll gives the keyboard back', (tester) async {
    await focusComposer(tester, TargetPlatform.iOS);
    await keyboard(tester, 300);

    await tester.tap(moreActionsButton);
    await settle(tester);
    await tester.tap(find.text('Create a poll'));
    await settle(tester);
    expect(find.text('Ranked choice'), findsOneWidget);

    await tester.tapAt(const Offset(20, 20));
    await settle(tester);

    expect(tester.testTextInput.isVisible, isTrue);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('a keyboard hidden before + stays hidden on ${platform.name}', (
      tester,
    ) async {
      await focusComposer(tester, platform);
      await keyboard(tester, 300);
      tester.testTextInput.hide();
      await keyboard(tester, 0);

      await tester.tap(moreActionsButton);
      await settle(tester);
      expect(find.text('Create a poll'), findsOneWidget);
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);

      expect(find.text('Create a poll'), findsNothing);
      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets('a hardware keyboard keeps its caret on ${platform.name}', (
      tester,
    ) async {
      await focusComposer(tester, platform);

      await tester.tap(moreActionsButton);
      await settle(tester);
      await tester.tapAt(const Offset(20, 20));
      await settle(tester);

      expect(tester.testTextInput.isVisible, isTrue);
    });
  }
}
