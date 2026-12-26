// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_design_system/design_system.dart';

Widget _host(Widget child, {double scale = 1}) => MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child:
            Scaffold(body: Center(child: SizedBox(width: 260, child: child))),
      ),
    );

bool _cutOff(WidgetTester tester, String text) =>
    tester.renderObject<RenderParagraph>(find.text(text)).didExceedMaxLines;

void main() {
  testWidgets('a marked menu item says it, smaller than its name', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        AppMenuItem(label: 'Muted', isDefault: true, onTap: () {}),
      ),
    );
    expect(find.bySemanticsLabel('Muted, default'), findsOneWidget);
    expect(
      tester.getSize(find.text('Default')).height,
      lessThan(tester.getSize(find.text('Muted')).height),
    );
  });

  testWidgets('an unmarked menu item says its name alone', (tester) async {
    await tester.pumpWidget(_host(AppMenuItem(label: 'Muted', onTap: () {})));
    expect(find.text('Default'), findsNothing);
    expect(find.bySemanticsLabel('Muted'), findsOneWidget);
  });

  for (final scale in [1.0, 1.3]) {
    testWidgets('a marked segment has room for both words at $scale', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          AppSegmentedControl.fill(
            options: const [
              AppSegmentedOption(label: 'Standard', isDefault: true),
              AppSegmentedOption(label: 'Strong'),
              AppSegmentedOption(label: 'Strongest'),
            ],
            selectedIndex: 0,
            onSegmentSelected: (_) {},
          ),
          scale: scale,
        ),
      );
      expect(find.bySemanticsLabel('Standard, default'), findsOneWidget);
      for (final word in ['Standard', 'Default', 'Strong', 'Strongest']) {
        expect(_cutOff(tester, word), isFalse, reason: word);
      }
    });
  }
}
