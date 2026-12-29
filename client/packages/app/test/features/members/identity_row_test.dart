// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An identity row's two buttons stand beside its label while there is room,
/// and under it on a narrow phone with large text.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/members/widgets/identity_row.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../ui_snapshot_support.dart' show loadRealFonts;

Future<void> _pump(WidgetTester tester, {required double textScale}) async {
  tester.view.physicalSize = const Size(320, 640);
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildTheme(Brightness.light, AppTokens.light),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topCenter,
          child: IdentityRow(
            title: 'Image',
            caption: 'Banner',
            trailing: [
              AppButton(label: 'Remove', onPressed: () {}),
              AppButton(label: 'Change', onPressed: () {}),
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(loadRealFonts);

  for (final scale in const [1.0, 1.3, 2.0, 3.0]) {
    testWidgets('both buttons and the label fit 320 px at ${scale}x', (
      tester,
    ) async {
      await _pump(tester, textScale: scale);
      expect(tester.takeException(), isNull);
      final caption = tester.getRect(find.text('Banner'));
      final remove = tester.getRect(find.text('Remove'));
      final change = tester.getRect(find.text('Change'));
      expect(change.right, lessThanOrEqualTo(320));
      // On one line: a caption squeezed to a letter a line grows many lines tall.
      expect(caption.height, lessThan(24 * scale));
      if (scale == 1) {
        expect(remove.left, greaterThan(caption.right));
      } else {
        expect(remove.top, greaterThan(caption.bottom));
      }
    });
  }
}
