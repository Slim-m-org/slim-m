// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Wire canvas objects turned into what the document paints.
library;

import 'dart:math' as math;

import 'package:slimm_api/api.dart' as api;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import 'canvas_module_tiles.dart';
import 'canvas_text_props.dart';

/// Converts a wire object into what the document paints, or null for a kind this client does not draw; shared by viewport pages, live placements and the catch-up feed.
CanvasStrokeInput? canvasStrokeInputFrom(api.CanvasObject object) {
  final input = _kindInputFrom(object);
  final frame = object.props[canvasFrameKey];
  return input == null || frame is! String ? input : input.inFrame(frame);
}

/// The props key naming the frame an object sits in (decision 0145).
const canvasFrameKey = 'frame_id';

CanvasStrokeInput? _kindInputFrom(api.CanvasObject object) {
  return switch (object.kind) {
    'stroke' => _strokeInputFrom(object),
    'image' => _imageInputFrom(object),
    'note' => _noteInputFrom(object),
    'shape' => _shapeInputFrom(object),
    'text' => _textInputFrom(object),
    'emoji' => _emojiInputFrom(object),
    'frame' => _frameInputFrom(object),
    api.canvasModuleTileKind => _moduleTileInputFrom(object),
    _ => null,
  };
}

/// A frame carries a title and, like a note, a fill and its opacity.
CanvasStrokeInput _frameInputFrom(api.CanvasObject object) {
  final title = object.props['title'];
  return CanvasStrokeInput(
    id: object.id,
    seq: object.seq,
    zIndex: object.zIndex,
    x: object.x,
    y: object.y,
    w: object.w,
    h: object.h,
    points: const [],
    width: 0,
    colorKey: 'note',
    authorId: object.authorId,
    kind: CanvasObjectKind.frame,
    text: title is String ? title : '',
    noteStyle: CanvasNoteStyle.fromWire(object.props),
  );
}

/// A module's tile: a plain rectangle to the document, which the app fills with the module's shared scene.
CanvasStrokeInput? _moduleTileInputFrom(api.CanvasObject object) {
  final tile = ModuleTileRef.fromProps(object.props);
  if (tile == null) return null;
  return CanvasStrokeInput(
    id: object.id,
    seq: object.seq,
    zIndex: object.zIndex,
    x: object.x,
    y: object.y,
    w: object.w,
    h: object.h,
    points: const [],
    width: 0,
    colorKey: '',
    authorId: object.authorId,
    kind: CanvasObjectKind.tile,
    tileKey: tile.key,
  );
}

/// A board stamp's one emoji (decision 0121), carried as the object's text and painted from a baked bitmap.
CanvasStrokeInput? _emojiInputFrom(api.CanvasObject object) {
  final emoji = object.props['emoji'];
  if (emoji is! String || emoji.isEmpty) return null;
  return CanvasStrokeInput(
    id: object.id,
    seq: object.seq,
    zIndex: object.zIndex,
    x: object.x,
    y: object.y,
    w: object.w,
    h: object.h,
    points: const [],
    width: 0,
    colorKey: '',
    authorId: object.authorId,
    kind: CanvasObjectKind.emoji,
    text: emoji,
  );
}

/// The widest stroke a viewer paints, in world units: the pen's widest setting at the lowest zoom, rounded up.
/// Props are opaque to the server, so a forged width could otherwise wash one stroke over the whole board.
const double maxWireStrokeWidth = 256;

/// Props are opaque to the server, so every field is checked with `is`: a
/// hard cast on a stored row that is wrong-typed would throw out of the
/// whole page or catch-up that carries it.
CanvasStrokeInput? _strokeInputFrom(api.CanvasObject object) {
  final raw = object.props['points'];
  if (raw is! List) return null;
  final width = object.props['width'];
  final color = object.props['color'];
  return CanvasStrokeInput(
    id: object.id,
    seq: object.seq,
    zIndex: object.zIndex,
    x: object.x,
    y: object.y,
    w: object.w,
    h: object.h,
    points: raw.whereType<num>().map((n) => n.toDouble()).toList(),
    width: width is num && width.isFinite && width > 0
        ? math.min(width.toDouble(), maxWireStrokeWidth)
        : 3,
    colorKey: color is String ? color : 'annotation',
    authorId: object.authorId,
    groupId: object.props['group'] is String
        ? object.props['group'] as String
        : null,
  );
}

/// Only `props.attachment` is read; the wire box already says how large to paint.
CanvasStrokeInput? _imageInputFrom(api.CanvasObject object) {
  final attachment = object.props['attachment'];
  if (attachment is! String) return null;
  return CanvasStrokeInput(
    id: object.id,
    seq: object.seq,
    zIndex: object.zIndex,
    x: object.x,
    y: object.y,
    w: object.w,
    h: object.h,
    points: const [],
    width: 0,
    colorKey: '',
    authorId: object.authorId,
    kind: CanvasObjectKind.image,
    attachmentId: attachment,
  );
}

/// A note carries its text and optional style; an edit op changes them later.
CanvasStrokeInput? _noteInputFrom(api.CanvasObject object) {
  final text = object.props['text'];
  if (text is! String) return null;
  return CanvasStrokeInput(
    id: object.id,
    seq: object.seq,
    zIndex: object.zIndex,
    x: object.x,
    y: object.y,
    w: object.w,
    h: object.h,
    points: const [],
    width: 0,
    colorKey: 'note',
    authorId: object.authorId,
    kind: CanvasObjectKind.note,
    text: text,
    fontSize: _noteFontSizeOf(object.props['font_size']),
    noteStyle: CanvasNoteStyle.fromWire(object.props),
  );
}

/// Props are opaque, so a note's size is trusted only inside the range the app offers; anything else paints at the old default.
double? _noteFontSizeOf(Object? raw) => raw is num && raw.isFinite
    ? raw.toDouble().clamp(minNoteFontSize, maxNoteFontSize)
    : null;

const double minNoteFontSize = 8;
const double maxNoteFontSize = 96;

/// A text box carries its text, a font step and a colour key; the last two fall back to the defaults.
CanvasStrokeInput? _textInputFrom(api.CanvasObject object) {
  final props = CanvasTextProps.fromWire(object.props);
  if (props == null) return null;
  return CanvasStrokeInput(
    id: object.id,
    seq: object.seq,
    zIndex: object.zIndex,
    x: object.x,
    y: object.y,
    w: object.w,
    h: object.h,
    points: const [],
    width: 0,
    colorKey: props.colorKey,
    authorId: object.authorId,
    kind: CanvasObjectKind.text,
    text: props.text,
    textSize: props.size,
  );
}

CanvasStrokeInput? _shapeInputFrom(api.CanvasObject object) {
  final shapeKind = canvasShapeKindFromWire(object.props['shape']);
  if (shapeKind == null) return null;
  return CanvasStrokeInput(
    id: object.id,
    seq: object.seq,
    zIndex: object.zIndex,
    x: object.x,
    y: object.y,
    w: object.w,
    h: object.h,
    points: const [],
    width: 0,
    colorKey: 'shape',
    authorId: object.authorId,
    kind: CanvasObjectKind.shape,
    shapeKind: shapeKind,
    flipX: object.props['flip_x'] == true,
    flipY: object.props['flip_y'] == true,
  );
}

/// The wire's `props.shape` string, or null for anything this client does
/// not recognise - the same "an unknown value paints nothing rather than
/// guessing" rule [canvasStrokeInputFrom] already applies to a whole kind.
CanvasShapeKind? canvasShapeKindFromWire(Object? raw) => switch (raw) {
  'rectangle' => CanvasShapeKind.rectangle,
  'ellipse' => CanvasShapeKind.ellipse,
  'line' => CanvasShapeKind.line,
  'arrow' => CanvasShapeKind.arrow,
  _ => null,
};

/// The reverse of [canvasShapeKindFromWire], for a placement request this
/// client sends.
String canvasShapeKindToWire(CanvasShapeKind kind) => switch (kind) {
  CanvasShapeKind.rectangle => 'rectangle',
  CanvasShapeKind.ellipse => 'ellipse',
  CanvasShapeKind.line => 'line',
  CanvasShapeKind.arrow => 'arrow',
};

/// Applies the props an `edit` wrote: any object takes its frame, a frame its title and fill, a note takes its text, a text box its text, font step and colour, a shape its primitive and flips.
void applyEditedProps(
  CanvasDocument document,
  String objectId,
  Map<String, dynamic> props,
) {
  if (document.edges.knows(objectId)) {
    // The frame carries the whole merged props, so a key it lacks was deleted.
    document.edges.replaceProps(objectId, props);
    return;
  }
  // Every edit carries the whole merged props, so a missing frame_id means the object left its frame.
  final frame = props[canvasFrameKey];
  document.setFrameOf(objectId, frame is String ? frame : null);
  if (document.kindOf(objectId) == CanvasObjectKind.frame) {
    final title = props['title'];
    document.setFrameLook(
      objectId,
      title: title is String ? title : '',
      style: CanvasNoteStyle.fromWire(props),
    );
    return;
  }
  if (document.kindOf(objectId) == CanvasObjectKind.shape) {
    // A shape draws from these three keys only; any other prop is for other clients.
    if (canvasShapeKindFromWire(props['shape']) case final kind?) {
      document.setShape(
        objectId,
        kind: kind,
        flipX: props['flip_x'] == true,
        flipY: props['flip_y'] == true,
      );
    }
    return;
  }
  if (document.kindOf(objectId) != CanvasObjectKind.text) {
    final text = props['text'];
    if (text is String) document.setNoteText(objectId, text);
    // A merged edit always carries the whole style, so it replaces what was held.
    if (document.kindOf(objectId) == CanvasObjectKind.note) {
      document.setNoteStyle(objectId, CanvasNoteStyle.fromWire(props));
    }
    return;
  }
  if (CanvasTextProps.fromWire(props) case final next?) {
    document.setTextBox(
      objectId,
      text: next.text,
      size: next.size,
      colorKey: next.colorKey,
    );
  }
}
