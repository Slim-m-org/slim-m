// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rounded corners of a frameless window that draws its own.
library;

import 'package:flutter/material.dart';

/// Erases [child]'s four corners to transparent, with a soft edge.
///
/// Not a [ClipRRect]: Impeller draws to the Linux window with one sample per
/// pixel, where a clip is all or nothing and the curve comes out as stairs. A
/// stroked circle is a shape it softens itself.
class RoundedWindowCorners extends StatelessWidget {
  const RoundedWindowCorners({
    super.key,
    required this.radius,
    required this.child,
  });

  final double radius;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(foregroundPainter: _CornerEraser(radius), child: child);
}

class _CornerEraser extends CustomPainter {
  const _CornerEraser(this.radius);

  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    // A ring from the curve outwards, wide enough to reach past the corner's tip.
    final ring = Paint()
      // Only the alpha counts: what it covers is taken out of the window.
      ..color = const Color(0xFF000000)
      ..blendMode = BlendMode.dstOut
      ..style = PaintingStyle.stroke
      ..strokeWidth = radius;
    for (final corner in const [
      Alignment.topLeft,
      Alignment.topRight,
      Alignment.bottomLeft,
      Alignment.bottomRight,
    ]) {
      final edge = corner.withinRect(Offset.zero & size);
      final centre = edge - Offset(corner.x * radius, corner.y * radius);
      canvas
        ..save()
        ..clipRect(Rect.fromPoints(centre, edge))
        ..drawCircle(centre, radius * 1.5, ring)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_CornerEraser old) => old.radius != radius;
}
