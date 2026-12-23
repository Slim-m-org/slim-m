// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The frames (decision 0145), in a layer of their own under the connections so a filled frame covers none of what is on it.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import 'canvas_document.dart';
import 'canvas_object_painter.dart';

/// Painted live rather than cached: a board holds few frames, and each is two rectangles, a border and a cached title.
class FramePainter extends CustomPainter {
  FramePainter({required this.document, required this.objects})
      : super(
          repaint: Listenable.merge([
            document,
            document.elevatedObjectId,
            // A rename that ends changes nothing on the document itself.
            document.frameTitleEdit,
          ]),
        );

  /// For a one-off picture of a board, away from a surface that already holds an [ObjectPainter].
  factory FramePainter.still({
    required CanvasDocument document,
    required Color ink,
    Map<String, Color> inkColors = const {},
  }) =>
      FramePainter(
        document: document,
        objects: ObjectPainter(
          ink: ink,
          inkColors: inkColors,
          textFontFamily: null,
          noteSpans: null,
          textSpans: null,
          noteSpansRevision: 0,
          elevationShadow: const [],
        ),
      );

  final CanvasDocument document;
  final ObjectPainter objects;

  @override
  void paint(Canvas canvas, Size size) {
    final drawn = <String>{};
    for (final slot in document.paintOrder) {
      final stroke = document.strokeAt(slot);
      // Every frame sorts below everything that is not one.
      if (stroke.kind != CanvasObjectKind.frame) break;
      drawn.add(stroke.id);
      objects.paintFrame(
        canvas,
        stroke,
        document.camera,
        elevated: stroke.id == document.elevatedObjectId.value,
        editing: stroke.id == document.frameTitleEdit.value,
      );
    }
    objects.noteLabels.retain(drawn);
  }

  void dispose() => objects.noteLabels.dispose();

  @override
  bool shouldRepaint(FramePainter oldDelegate) => oldDelegate != this;
}
