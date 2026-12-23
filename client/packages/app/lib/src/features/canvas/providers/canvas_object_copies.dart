// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An object on the board turned back into what the server was given for it.
library;

import 'package:slimm_api/api.dart' as api;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_module_tiles.dart';
import 'canvas_object_inputs.dart';
import 'canvas_text_props.dart';

/// A copy of the live object [id] to place again, or null for one the board does not hold.
/// It carries what this client reads of an object, the reverse of [canvasStrokeInputFrom].
api.CanvasObject? canvasObjectCopy(CanvasDocument document, String id) {
  final held = document.liveStroke(id);
  final own = held == null ? null : _propsOf(held);
  if (held == null || own == null) return null;
  return api.CanvasObject(
    id: id,
    kind: held.kind == CanvasObjectKind.tile
        ? api.canvasModuleTileKind
        : held.kind.name,
    zIndex: held.zIndex,
    x: held.x,
    y: held.y,
    w: held.w,
    h: held.h,
    props: {...own, canvasFrameKey: ?held.frameId},
    authorId: held.authorId,
    seq: held.seq,
    createdAt: 0,
  );
}

Map<String, dynamic>? _propsOf(CanvasStroke held) => switch (held.kind) {
  CanvasObjectKind.stroke => {
    'points': [
      for (final (i, at) in held.points.indexed)
        at - (i.isEven ? held.x : held.y),
    ],
    'width': held.width,
    'color': held.colorKey,
    'group': ?held.groupId,
  },
  CanvasObjectKind.image => {'attachment': held.attachmentId},
  CanvasObjectKind.note => {
    'text': held.text,
    'font_size': ?held.fontSize,
    ..._styleOf(held),
  },
  CanvasObjectKind.shape => {
    'shape': canvasShapeKindToWire(held.shapeKind!),
    if (held.flipX) 'flip_x': true,
    if (held.flipY) 'flip_y': true,
  },
  CanvasObjectKind.text => CanvasTextProps(
    text: held.text!,
    size: held.textSize!,
    colorKey: held.colorKey,
  ).toWire(),
  CanvasObjectKind.emoji => {'emoji': held.text},
  CanvasObjectKind.frame => {
    if (held.text case final title? when title.isNotEmpty) 'title': title,
    ..._styleOf(held),
  },
  CanvasObjectKind.tile => switch (ModuleTileRef.fromKey(held.tileKey!)) {
    final tile? => {'module_id': tile.moduleId, 'tile': tile.tile},
    null => null,
  },
  CanvasObjectKind.edge => null,
};

Map<String, dynamic> _styleOf(CanvasStroke held) => {
  for (final MapEntry(:key, :value) in held.noteStyle.toWire().entries)
    key: ?value,
};
