// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A phone picker row shows its label and its value in full
/// at every phone width and text size.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_section_header.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_select_row.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart';

const _rows = [
  ('Who can join', 'People with an invite', false, true),
  ('Message page size', 'Standard (50)', true, false),
];

Future<List<String>> _cut(
  WidgetTester tester, {
  required String label,
  required String value,
  required bool isDefault,
  required bool icon,
  required double width,
  required double scale,
}) async {
  tester.view.physicalSize = Size(width, 900);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.dark, AppTokens.dark),
      builder: (context, child) => MediaQuery.withClampedTextScaling(
        minScaleFactor: scale,
        maxScaleFactor: scale,
        child: child!,
      ),
      home: Scaffold(
        body: ListView(
          padding: const EdgeInsets.all(AppSpacing.s16),
          children: [
            SettingsSectionCard(
              children: [
                SettingsSelectRow<int>(
                  label: label,
                  leading: icon ? const Icon(AppIcons.members) : null,
                  value: 1,
                  choices: [
                    SettingsChoice(
                      value: 1,
                      label: value,
                      isDefault: isDefault,
                    ),
                  ],
                  onChanged: (_) {},
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
  final cut = <String>[];
  // The value alone: the mark is for the open list.
  expect(find.text(kDefaultMarkWord), findsNothing);
  for (final text in [label, value]) {
    final paragraph = tester.renderObject<RenderParagraph>(
      find.textContaining(text),
    );
    final full = paragraph.getMaxIntrinsicWidth(double.infinity);
    // Text allowed one line only is cut when it is given less than it needs.
    if (paragraph.didExceedMaxLines ||
        (paragraph.maxLines == 1 && paragraph.size.width < full - 0.01)) {
      cut.add('$text at ${width.toInt()} x$scale');
    }
  }
  return cut;
}

void main() {
  setUpAll(loadRealFonts);

  for (final (label, value, isDefault, icon) in _rows) {
    testWidgets('"$label" cuts nothing off on any phone', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final cut = <String>[];
      for (var width = 320.0; width <= 440; width += 1) {
        for (final scale in [1.0, 1.15, 1.3, 1.5, 1.75, 2.0]) {
          cut.addAll(
            await _cut(
              tester,
              label: label,
              value: value,
              isDefault: isDefault,
              icon: icon,
              width: width,
              scale: scale,
            ),
          );
        }
      }
      expect(cut, isEmpty);
    });
  }
}
