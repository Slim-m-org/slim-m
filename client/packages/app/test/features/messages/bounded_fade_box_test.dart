// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A cut-off message fades into whatever is behind it, by the pixels painted.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/features/messages/widgets/bounded_fade_box.dart';

import '../../support/painted_pixels.dart';
import '../../ui_snapshot_support.dart' show snapshotBoundary;

const _ground = Color(0xFF00FF00);
const _text = Color(0xFFFF0000);

void main() {
  for (final (what, height, bottom) in [
    ('a long child ends in the ground behind it', 300.0, _ground),
    ('a short child stays whole', 100.0, _text),
  ]) {
    testWidgets(what, (tester) async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: snapshotBoundary,
          child: ColoredBox(
            color: _ground,
            child: Align(
              alignment: Alignment.topLeft,
              child: BoundedFadeBox(
                maxHeight: 100,
                child: SizedBox(
                  width: 50,
                  height: height,
                  child: const ColoredBox(color: _text),
                ),
              ),
            ),
          ),
        ),
      );
      final painted = await PaintedPixels.read(tester);
      List<double> row(double y) => painted.mean(Rect.fromLTWH(0, y, 50, 1));
      expect(row(50), [255, 0, 0]);
      final want = [bottom.r * 255, bottom.g * 255, bottom.b * 255];
      expect(PaintedPixels.distance(row(99), want), lessThan(8));
    });
  }
}
