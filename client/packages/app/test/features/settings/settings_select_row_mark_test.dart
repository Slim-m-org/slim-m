// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Where the "Default" mark of a [SettingsSelectRow] stands: never in the closed row, at the end
/// of its row in every list the row opens.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_select_row.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';

const _name = 'Never';

Future<void> _pump(
  WidgetTester tester, {
  required double width,
  int count = 3,
  double scale = 1,
  String name = _name,
  bool sub = false,
  String? description,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      builder: (context, child) => MediaQuery.withClampedTextScaling(
        minScaleFactor: scale,
        maxScaleFactor: scale,
        child: child!,
      ),
      home: Scaffold(
        body: SettingsSectionCard(
          children: [
            SettingsSelectRow<int>(
              label: 'Check',
              description: description,
              sub: sub,
              value: 0,
              choices: [
                SettingsChoice(value: 0, label: name, isDefault: true),
                for (var i = 1; i < count; i++)
                  SettingsChoice(value: i, label: 'Choice $i'),
              ],
              onChanged: (_) {},
            ),
          ],
        ),
      ),
    ),
  );
}

/// Where the words of [text] end; its box goes on to the mark.
double _wordsEnd(WidgetTester tester, Finder text) =>
    tester.getTopLeft(text).dx +
    tester
        .renderObject<RenderParagraph>(text)
        .getMaxIntrinsicWidth(double.infinity);

void main() {
  setUpAll(loadRealFonts);

  for (final (sub, description) in [
    (false, null),
    (false, 'What it governs.'),
    (true, null),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'closed, the value stands alone (sub $sub, $description, x$scale)',
        (tester) async {
          await _pump(
            tester,
            width: 320,
            scale: scale,
            sub: sub,
            description: description,
          );
          expect(find.text(kDefaultMarkWord), findsNothing);
          expect(
            find.bySemanticsLabel(RegExp('Check, currently Never, default')),
            findsOneWidget,
          );
        },
      );
    }
  }

  for (final (where, width, count) in [
    ('a dropdown', 1000.0, 3),
    ('a searchable dropdown', 1000.0, 12),
    ('a sheet', 390.0, 3),
    ('a searchable sheet', 390.0, 12),
  ]) {
    testWidgets('open as $where, the mark stands at the end of the row', (
      tester,
    ) async {
      await _pump(tester, width: width, count: count);
      await tester.tap(find.text('Check'));
      await tester.pumpFrames(
        tester.widget(find.bySubtype<MaterialApp>()),
        const Duration(milliseconds: 600),
      );
      final name = tester.getRect(find.text(_name).last);
      final words = _wordsEnd(tester, find.text(_name).last);
      final mark = tester.getRect(find.text(kDefaultMarkWord));
      expect(mark.left - words, greaterThan(40));
      expect(mark.center.dy, moreOrLessEquals(name.center.dy, epsilon: 3));
      final check = tester.getRect(find.byIcon(AppIcons.check));
      if (check.left > words) {
        expect(check.left - mark.right, inInclusiveRange(4, 16));
      }
    });
  }

  for (final width in [320.0, 1000.0]) {
    testWidgets('open at $width and twice the text, a long name is not cut', (
      tester,
    ) async {
      const long = 'When it cannot be told apart';
      await _pump(tester, width: width, scale: 2, name: long);
      await tester.tap(find.text('Check'));
      await tester.pumpFrames(
        tester.widget(find.bySubtype<MaterialApp>()),
        const Duration(milliseconds: 600),
      );
      expect(find.text(kDefaultMarkWord), findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.text(long).last,
      );
      expect(paragraph.overflow, isNot(TextOverflow.ellipsis));
      expect(paragraph.maxLines, isNull);
      expect(tester.takeException(), isNull);
    });
  }
}
