// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The colours really painted under `snapshotBoundary`, for what no widget or
/// layer can tell: whether something shows through, and whether two areas that
/// should be one surface differ.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../ui_snapshot_support.dart' show snapshotBoundary;

class PaintedPixels {
  const PaintedPixels._(this.width, this.height, this._rgba);

  /// What is on screen now, one pixel for each logical one.
  static Future<PaintedPixels> read(WidgetTester tester) async {
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(snapshotBoundary),
    );
    return (await tester.runAsync(() async {
      final image = await boundary.toImage();
      final bytes = await image.toByteData();
      final read = PaintedPixels._(image.width, image.height, bytes!);
      image.dispose();
      return read;
    }))!;
  }

  final int width;
  final int height;
  final ByteData _rgba;

  /// The mean red, green and blue of [area].
  List<double> mean(Rect area) {
    final sum = [0.0, 0.0, 0.0];
    var count = 0;
    for (var y = area.top.round(); y < area.bottom.round(); y++) {
      for (var x = area.left.round(); x < area.right.round(); x++) {
        for (var c = 0; c < 3; c++) {
          sum[c] += _rgba.getUint8((y * width + x) * 4 + c);
        }
        count++;
      }
    }
    return [for (final s in sum) s / count];
  }

  /// How many different colours [area] holds: one on a plain surface.
  int colours(Rect area) => {
    for (var y = area.top.round(); y < area.bottom.round(); y++)
      for (var x = area.left.round(); x < area.right.round(); x++)
        _rgba.getUint32((y * width + x) * 4),
  }.length;

  /// The largest difference in one channel between the means of two areas.
  double step(Rect a, Rect b) => distance(mean(a), mean(b));

  /// The rows of [area] that differ from the row above by more than [limit].
  List<int> edges(Rect area, {required double limit}) {
    Rect row(int y) => Rect.fromLTWH(area.left, y.toDouble(), area.width, 1);
    return [
      for (var y = area.top.ceil() + 1; y < area.bottom.floor(); y++)
        if (step(row(y - 1), row(y)) > limit) y,
    ];
  }

  static double distance(List<double> a, List<double> b) =>
      [for (var c = 0; c < 3; c++) (a[c] - b[c]).abs()].reduce(math.max);
}
