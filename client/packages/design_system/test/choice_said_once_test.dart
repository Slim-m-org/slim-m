// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A screen reader hears what a control says once, not its name and its content both.
library;

import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

List<String> _said(SemanticsNode root) {
  final said = <String>[];
  void walk(SemanticsNode node) {
    if (node.label.isNotEmpty) said.add(node.label);
    node.visitChildren((child) {
      walk(child);
      return true;
    });
  }

  walk(root);
  return said;
}

void main() {
  for (final (labelSaysAll, expected) in [
    (true, ['Pick a day']),
    (false, ['Pick a day', 'Mon']),
  ]) {
    testWidgets(
        'a named target tells its content only when asked to: '
        '$labelSaysAll', (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: FocusableTapTarget(
              semanticLabel: 'Pick a day',
              labelSaysAll: labelSaysAll,
              onTap: () {},
              builder: (_, __, ___) => const Text('Mon'),
            ),
          ),
        ),
      );

      final target = find.byWidgetPredicate((w) => w is FocusableTapTarget);
      expect(_said(tester.getSemantics(target)), expected);
      handle.dispose();
    });
  }

  testWidgets('a segment of an inline row is named once', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.light, AppTokens.light),
        home: Scaffold(
          body: AppSegmentedControl.inline(
            options: const [
              AppSegmentedOption(label: 'Never'),
              AppSegmentedOption(label: '30 days'),
            ],
            selectedIndex: 0,
            onSegmentSelected: (_) {},
          ),
        ),
      ),
    );

    final row = find.byType(AppSegmentedControl);
    expect(_said(tester.getSemantics(row)), ['Never', '30 days']);
    handle.dispose();
  });
}
