// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a screen reader calls one object on the board, the same whether it is listed or selected.
library;

import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_edge_label.dart';

String canvasObjectWords(CanvasDocument document, String id) {
  String written(String kind, String empty) {
    final text = document.textOf(id);
    return '$kind: ${text == null || text.isEmpty ? empty : text}';
  }

  return switch (document.kindOf(id)) {
    CanvasObjectKind.note => written('Note', '(empty)'),
    CanvasObjectKind.image => 'Image',
    CanvasObjectKind.emoji => 'Emoji stamp',
    CanvasObjectKind.tile => 'Module tile',
    CanvasObjectKind.shape => 'Shape',
    CanvasObjectKind.frame => written('Frame', '(untitled)'),
    CanvasObjectKind.text => written('Text', '(empty)'),
    CanvasObjectKind.edge => edgeSemanticLabel(document, id),
    CanvasObjectKind.stroke || null => 'Drawing',
  };
}
