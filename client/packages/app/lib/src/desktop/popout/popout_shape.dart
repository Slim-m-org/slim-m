// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a pop-out keeps its video's shape when one side is dragged.
///
/// GTK applies a locked shape by shrinking whichever side is too long, so on
/// Wayland pulling one side out changed nothing and only a corner could grow
/// the window. A side drag is therefore left free, and the window takes the
/// size this gives once it stops.
library;

import 'dart:ui' show Size;

import '../desktop_window_port.dart' show ResizeEdge;

bool isSideEdge(ResizeEdge edge) => switch (edge) {
  ResizeEdge.top || ResizeEdge.bottom => true,
  ResizeEdge.left || ResizeEdge.right => true,
  _ => false,
};

/// The size of shape [aspect] that keeps the length [edge] was dragged to, never under [min].
Size sizeAfterSideDrag(
  ResizeEdge edge,
  Size now, {
  required double aspect,
  required Size min,
}) {
  final widthLeads = edge == ResizeEdge.left || edge == ResizeEdge.right;
  final wanted = widthLeads ? now.width : now.height * aspect;
  final least = min.width > min.height * aspect
      ? min.width
      : min.height * aspect;
  final width = wanted < least ? least : wanted;
  return Size(width.roundToDouble(), (width / aspect).roundToDouble());
}
