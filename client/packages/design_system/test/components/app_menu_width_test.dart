// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// [AppMenu] is as wide as its longest entry, so no action is cut short.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

/// Longer than the asked width in the test font, which draws every letter square.
const _long = 'Add sub-category';

Future<void> _pump(WidgetTester tester, String label, {double scale = 1}) =>
    tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(800, 600),
            textScaler: TextScaler.linear(scale),
          ),
          child: Scaffold(
            body: Center(
              child: AppMenu(
                width: 200,
                children: [
                  AppMenuItem(label: label, leading: AppIcons.edit),
                  const AppMenuDivider(),
                  AppMenuItem(label: 'No', onTap: () {}),
                ],
              ),
            ),
          ),
        ),
      ),
    );

bool _whole(WidgetTester tester, String label) {
  final line = tester.renderObject<RenderParagraph>(
    find.descendant(
      of: find.text(label),
      matching: find.byWidgetPredicate((w) => w is RichText),
    ),
  );
  return line.size.width >= line.getMaxIntrinsicWidth(double.infinity);
}

void main() {
  for (final scale in [1.0, 1.2]) {
    testWidgets('a long entry is read whole at $scale times the letters', (
      tester,
    ) async {
      await _pump(tester, _long, scale: scale);
      expect(_whole(tester, _long), isTrue);
    });
  }

  testWidgets('short entries keep the asked width', (tester) async {
    await _pump(tester, 'Yes');
    final card = find.byWidgetPredicate((w) => w is AppMenu);
    expect(tester.getSize(card).width, 200);
  });

  testWidgets('a name too long for any menu is still cut', (tester) async {
    await _pump(tester, 'Move out of ${'a very long name ' * 8}');
    final card = find.byWidgetPredicate((w) => w is AppMenu);
    expect(tester.getSize(card).width, 360);
  });
}
