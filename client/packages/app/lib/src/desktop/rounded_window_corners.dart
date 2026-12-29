// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rounded corners of a frameless window that draws its own.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Erases [child]'s four corners to transparent, with a soft edge.
///
/// Not a [ClipRRect]: Impeller draws to the Linux window with one sample per
/// pixel, where a clip is all or nothing and the curve comes out as stairs.
class RoundedWindowCorners extends StatelessWidget {
  const RoundedWindowCorners({
    super.key,
    required this.radius,
    required this.child,
  });

  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: _CornerEraser(
      radius: radius,
      pixel: 1 / MediaQuery.devicePixelRatioOf(context),
    ),
    child: child,
  );
}

class _CornerEraser extends CustomPainter {
  const _CornerEraser({required this.radius, required this.pixel});

  final double radius;
  final double pixel;

  @override
  void paint(Canvas canvas, Size size) {
    final outer = radius + pixel / 2;
    final inner = radius - pixel / 2;
    for (final corner in const [
      Alignment.topLeft,
      Alignment.topRight,
      Alignment.bottomLeft,
      Alignment.bottomRight,
    ]) {
      final edge = corner.withinRect(Offset.zero & size);
      final centre = edge - Offset(corner.x * radius, corner.y * radius);
      // Only the alpha counts: what it covers is taken out of the window.
      final erase = Paint()
        ..blendMode = BlendMode.dstOut
        ..shader = ui.Gradient.radial(
          centre,
          outer,
          const [Color(0x00000000), Color(0xFF000000)],
          [inner / outer, 1],
        );
      canvas.drawRect(Rect.fromPoints(centre, edge), erase);
    }
  }

  @override
  bool shouldRepaint(_CornerEraser old) =>
      old.radius != radius || old.pixel != pixel;
}
