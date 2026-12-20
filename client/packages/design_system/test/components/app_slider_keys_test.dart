// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A stepping slider answers the whole slider keyboard: arrows, Page Up and
/// Down, Home and End, and the browser's own focus hands the keys to it.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

Future<List<double>> _pump(
  WidgetTester tester, {
  double? pageStep = 50,
  bool autofocus = true,
}) async {
  final changes = <double>[];
  var value = 100.0;
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => SizedBox(
            width: 300,
            child: AppSlider(
              semanticLabel: 'Seek',
              value: value,
              max: 200,
              keyStep: 10,
              pageStep: pageStep,
              autofocus: autofocus,
              onChanged: (v) => setState(() {
                value = v;
                changes.add(v);
              }),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return changes;
}

void main() {
  testWidgets(
      'arrows step, Page Up and Down take the page, Home and End the ends', (
    tester,
  ) async {
    final changes = await _pump(tester);
    for (final key in [
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.pageUp,
      LogicalKeyboardKey.pageDown,
      LogicalKeyboardKey.end,
      LogicalKeyboardKey.home,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    expect(changes, [110, 100, 150, 100, 200, 0]);
  });

  testWidgets('a page past either end stops at the end', (tester) async {
    final changes = await _pump(tester, pageStep: 150);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    expect(changes, [200, 200]);
  });

  testWidgets('without a page step the page keys are left alone', (
    tester,
  ) async {
    final changes = await _pump(tester, pageStep: null);
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    expect(changes, isEmpty);
  });

  testWidgets('the browser focusing the slider node hands it the keys', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    final changes = await _pump(tester, autofocus: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(changes, isEmpty, reason: 'nothing has focus yet');

    tester.semantics.performAction(
      find.semantics.byAction(SemanticsAction.increase),
      SemanticsAction.focus,
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    expect(changes, [150]);
    handle.dispose();
  });

  testWidgets('a press on the track leaves the keys with the slider', (
    tester,
  ) async {
    final changes = await _pump(tester, autofocus: false);
    await tester.tapAt(tester.getCenter(find.byType(Slider)));
    await tester.pump();
    changes.clear();
    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    expect(changes, hasLength(1));
  });
}
