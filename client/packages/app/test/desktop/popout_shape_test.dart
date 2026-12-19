// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Dragging one side of a pop-out resizes it, and it keeps the video's shape.
library;

import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:slimm_app/src/desktop/desktop_window_port.dart' show ResizeEdge;
import 'package:slimm_app/src/desktop/popout/popout_shape.dart';

const _min = Size(240, 160);

Size _after(ResizeEdge edge, Size now, {double aspect = 16 / 9}) =>
    sizeAfterSideDrag(edge, now, aspect: aspect, min: _min);

void main() {
  test('pulling a side out grows the window, where the lock kept 640x360', () {
    expect(
      _after(ResizeEdge.right, const Size(960, 360)),
      const Size(960, 540),
    );
    expect(_after(ResizeEdge.left, const Size(960, 360)), const Size(960, 540));
    expect(
      _after(ResizeEdge.bottom, const Size(640, 540)),
      const Size(960, 540),
    );
    expect(_after(ResizeEdge.top, const Size(640, 540)), const Size(960, 540));
  });

  test('pushing a side in shrinks it, down to the smallest size', () {
    expect(
      _after(ResizeEdge.right, const Size(480, 360)),
      const Size(480, 270),
    );
    expect(
      _after(ResizeEdge.right, const Size(240, 360)),
      const Size(284, 160),
    );
    expect(
      _after(ResizeEdge.bottom, const Size(640, 160), aspect: 9 / 16),
      const Size(240, 427),
    );
  });

  test('only the four sides count as sides', () {
    expect(ResizeEdge.values.where(isSideEdge), {
      ResizeEdge.top,
      ResizeEdge.bottom,
      ResizeEdge.left,
      ResizeEdge.right,
    });
  });
}
