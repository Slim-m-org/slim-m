// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A settings segmented row never cuts a choice's label, beside its label in the control column or stacked on a phone.
library;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_control_column.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_segmented_row.dart';
import 'package:slimm_app/src/features/settings/widgets/settings_select_row.dart';
import 'package:slimm_design_system/design_system.dart';

const _labels = ['Small', 'Default', 'Large', 'Extra large'];

void main() {
  for (final width in [360.0, 411.0, 520.0, 900.0]) {
    testWidgets('no reaction size label is cut at $width', (tester) async {
      tester.view.physicalSize = Size(width, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(Brightness.light, AppTokens.light),
          home: Scaffold(
            body: SettingsControlColumn(
              child: SettingsSegmentedRow<int>(
                label: 'Reaction size',
                value: 1,
                choices: [
                  for (final (i, l) in _labels.indexed)
                    SettingsChoice(value: i, label: l),
                ],
                onChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      for (final label in _labels) {
        final box = tester.renderObject<RenderParagraph>(find.text(label));
        final natural = (TextPainter(
          text: box.text,
          textDirection: TextDirection.ltr,
        )..layout()).width;
        expect(
          box.size.width,
          greaterThanOrEqualTo(natural - 0.5),
          reason: label,
        );
      }
    });
  }
}
