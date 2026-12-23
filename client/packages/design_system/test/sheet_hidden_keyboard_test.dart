// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Closing a sheet, or the dialog it is on a wider window, must not bring back a keyboard the user had hidden,
/// and must give the caret back where no on-screen keyboard ever showed.
///
/// Android's back button hides the keyboard but leaves the field focused; the
/// sheet gives focus back when it closes, and a focused field asks for the
/// keyboard again.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

Future<void> _pump(WidgetTester tester, Size size) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(
        Brightness.dark,
        AppTokens.dark,
      ).copyWith(platform: TargetPlatform.android),
      builder: (context, child) => OnScreenKeyboardWatch(child: child!),
      navigatorObservers: [HiddenKeyboardObserver()],
      home: Builder(
        builder: (context) => Scaffold(
          body: Column(
            children: [
              for (final key in const [Key('field'), Key('other')])
                TextField(key: key),
              GestureDetector(
                onTap: () => showAppSheet<void>(
                  context,
                  builder: (_) => const SizedBox(height: 80, child: Text('in')),
                ),
                child: const Text('open'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  await _focus(tester, 'field');
}

Future<void> _focus(WidgetTester tester, String field) async {
  await tester.tap(find.byKey(Key(field)));
  await tester.pump();
}

/// What the system reports while its keyboard is up, and once it is hidden.
Future<void> _keyboard(WidgetTester tester, double height) async {
  tester.view.viewInsets = FakeViewPadding(bottom: height);
  await tester.pump();
}

bool _caretIn(WidgetTester tester, String field) => tester
    .state<EditableTextState>(
      find.descendant(
        of: find.byKey(Key(field)),
        matching: find.byWidgetPredicate((w) => w is EditableText),
      ),
    )
    .widget
    .focusNode
    .hasPrimaryFocus;

Future<void> _openAndClose(WidgetTester tester) async {
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  Navigator.of(tester.element(find.text('in'))).pop();
  await tester.pumpAndSettle();
}

void main() {
  for (final size in const [Size(390, 844), Size(844, 390)]) {
    final wide = size.width.toInt();
    testWidgets(
        'at $wide wide a keyboard the user hid stays hidden after a sheet closes',
        (
      tester,
    ) async {
      await _pump(tester, size);
      await _keyboard(tester, 200);
      tester.testTextInput.hide();
      await _keyboard(tester, 0);
      expect(tester.testTextInput.isVisible, isFalse);

      await _openAndClose(tester);

      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets(
        'at $wide wide a keyboard that moved to the next field before it was hidden stays hidden',
        (tester) async {
      await _pump(tester, size);
      await _keyboard(tester, 200);
      await _focus(tester, 'other');
      tester.testTextInput.hide();
      await _keyboard(tester, 0);

      await _openAndClose(tester);

      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets(
        'at $wide wide a keyboard that is up stays up after a sheet closes', (
      tester,
    ) async {
      await _pump(tester, size);
      await _keyboard(tester, 200);
      expect(tester.testTextInput.isVisible, isTrue);

      await _openAndClose(tester);

      expect(tester.testTextInput.isVisible, isTrue);
    });

    testWidgets(
        'at $wide wide a hardware keyboard keeps its caret after a sheet closes',
        (tester) async {
      await _pump(tester, size);

      await _openAndClose(tester);

      expect(_caretIn(tester, 'field'), isTrue);
    });

    testWidgets(
        'at $wide wide a keyboard seen up for one field says nothing about the next',
        (tester) async {
      await _pump(tester, size);
      await _keyboard(tester, 200);
      await _keyboard(tester, 0);
      await _focus(tester, 'other');

      await _openAndClose(tester);

      expect(_caretIn(tester, 'other'), isTrue);
    });
  }
}
