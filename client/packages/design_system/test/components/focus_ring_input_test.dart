// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A focus ring answers the keyboard, never a mouse click or a slider drag.
library;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_design_system/src/components/forms/slider_shapes.dart';

Color? _ringColor(WidgetTester tester) {
  final theme = SliderTheme.of(tester.element(find.bySubtype<Slider>()));
  return (theme.thumbShape! as TroughThumbShape).ringColor;
}

bool _ring(WidgetTester tester) =>
    _ringColor(tester) == AppTokens.dark.focusRing;

bool _boxRing(WidgetTester tester) => tester
    .widgetList<Container>(find.byWidgetPredicate((w) => w is Container))
    .map((c) => c.decoration)
    .whereType<BoxDecoration>()
    .any((d) => d.border?.top.color == AppTokens.dark.focusRing);

void main() {
  testWidgets('dragging a focused slider with a mouse draws no ring', (
    tester,
  ) async {
    var value = 40.0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => AppSlider(
              value: value,
              autofocus: true,
              keyStep: 5,
              semanticLabel: 'Volume',
              onChanged: (v) => setState(() => value = v),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.drag(
      find.bySemanticsLabel('Volume').first,
      const Offset(120, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(value, isNot(40));
    expect(_ring(tester), isFalse);

    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(_ring(tester), isFalse, reason: 'not a key the slider answers');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump();
    expect(_ring(tester), isTrue, reason: 'its own key brings it back');
    expect(_boxRing(tester), isFalse, reason: 'round the thumb, not the bar');
  });

  testWidgets('the tall slider keeps its ring round the trough', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark, AppTokens.dark),
        home: Scaffold(
          body: AppSlider(
            value: 40,
            tall: true,
            onChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(_ringColor(tester), isNull);
    expect(_boxRing(tester), isTrue);
  });
}
