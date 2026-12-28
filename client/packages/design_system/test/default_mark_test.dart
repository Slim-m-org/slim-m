// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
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
  // The test font is as wide as it is high, so nothing would fit as it does in the app.
  setUpAll(() async {
    final loader = FontLoader('packages/slimm_design_system/IBM Plex Sans');
    for (final weight in ['Regular', 'Medium']) {
      final bytes = File('fonts/IBMPlexSans-$weight.ttf').readAsBytesSync();
      loader.addFont(Future.value(ByteData.sublistView(bytes)));
    }
    await loader.load();
  });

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

  Widget row({required int selected}) => AppMenuSegmentedRow(
        label: 'Noise suppression',
        options: const [
          AppSegmentedOption(label: 'Standard', isDefault: true),
          AppSegmentedOption(label: 'Strong'),
          AppSegmentedOption(label: 'Strongest'),
        ],
        selectedIndex: selected,
        onSelected: (_) {},
      );

  for (final scale in [1.0, 1.3]) {
    testWidgets(
        'a segment holds its name alone, the label line the default '
        'at $scale', (tester) async {
      await tester.pumpWidget(_host(row(selected: 1), scale: scale));
      expect(find.bySemanticsLabel('Standard, default'), findsOneWidget);
      expect(find.text('Default'), findsNothing);
      for (final word in ['Standard', 'Strong', 'Strongest']) {
        expect(_cutOff(tester, word), isFalse, reason: word);
      }
      final mark = tester.getRect(find.text('Default: Standard'));
      expect(mark.bottom, lessThan(tester.getRect(find.text('Strong')).top));
      expect(
        mark.left,
        greaterThan(tester.getRect(find.text('Noise suppression')).left),
      );
    });
  }

  testWidgets('choosing the default says nothing more and moves nothing', (
    tester,
  ) async {
    await tester.pumpWidget(_host(row(selected: 1)));
    final before = tester.getTopLeft(find.text('Strongest')).dy;
    await tester.pumpWidget(_host(row(selected: 0)));
    expect(find.textContaining('Default'), findsNothing);
    expect(tester.getTopLeft(find.text('Strongest')).dy, before);
  });
}
