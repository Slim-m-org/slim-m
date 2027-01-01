// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The outline of a slot that holds nothing yet.
library;

import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// A one-pixel dashed rounded edge; Flutter has no dashed [Border].
class DashedEdge extends CustomPainter {
  const DashedEdge(this.colour);

  final Color colour;

  static const _dash = 4.0;
  static const _gap = 3.0;

  @override
  void paint(Canvas canvas, Size size) {
    final edge = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(0.5),
      const Radius.circular(AppRadii.card),
    );
    final paint = Paint()
      ..color = colour
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (final PathMetric metric in (Path()..addRRect(edge)).computeMetrics()) {
      for (var d = 0.0; d < metric.length; d += _dash + _gap) {
        canvas.drawPath(metric.extractPath(d, d + _dash), paint);
      }
    }
  }

  @override
  bool shouldRepaint(DashedEdge old) => old.colour != colour;
}
