// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'canvas_document.dart';

/// The resize and reorder gesture's own reads: what kind an object is,
/// who authored it, and its current stacking order. Split out of
/// `canvas_document.dart`, which crossed the 500-line hard limit once this
/// group and the accessibility summary's `liveCountsByKind` both landed on
/// it; an `extension` rather than a second class, since these still need
/// `CanvasDocument`'s own private slot table, and a `part of` file shares
/// that access without exposing it beyond this library.
/// Frames nest at most 8 deep on the server; this is the walk's own ceiling for a chain it cannot trust.
const int _maxFrameChain = 16;

extension CanvasDocumentSelection on CanvasDocument {
  /// A dying object must not stay offered a resize, reorder or delete.
  void _releaseSelection(String id) {
    if (selectedObjectId.value == id) selectedObjectId.value = null;
    multiSelection.release(id);
    if (elevatedObjectId.value == id) elevatedObjectId.value = null;
  }

  /// The kind a live object was placed as, or null if [id] is unknown or has
  /// been removed. What a resize gesture needs to refuse a stroke: an image,
  /// a note and a shape all have a box with nothing thinner inside it to
  /// distort, but a stroke's ink is the thing a box would distort.
  CanvasObjectKind? kindOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (slot == null && edges.isAlive(id)) return CanvasObjectKind.edge;
    return (stroke != null && stroke.alive) ? stroke.kind : null;
  }

  /// A live note's own full text, or null if [id] is unknown, removed, or
  /// not a note. The one content field the current selection's own
  /// accessibility node needs beyond [kindOf] - nothing else places text
  /// as an object's content, and the painter's own clipping never touches
  /// this copy of it.
  String? textOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    return (stroke != null && stroke.alive) ? stroke.text : null;
  }

  /// A live object's author, or null if [id] is unknown, removed, or was
  /// authored by a since-deleted account. What a resize or reorder gesture
  /// on the *current selection* needs to decide authorship without a fresh
  /// hit test - unlike a move or an erase, the pointer is over a handle or a
  /// toolbar button, not the object itself.
  String? authorIdOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (slot == null) return edges.liveEdge(id)?.authorId;
    return (stroke != null && stroke.alive) ? stroke.authorId : null;
  }

  /// A live object's current `zIndex`, or null if [id] is unknown or has
  /// been removed.
  int? zIndexOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (slot == null) return edges.liveEdge(id)?.zIndex;
    return (stroke != null && stroke.alive) ? stroke.zIndex : null;
  }

  /// Sets a live object's `zIndex` directly, with no reindexing: unlike
  /// [CanvasDocument.moveObject], paint order is not part of the spatial
  /// grid's own key, so there is no slot to free and re-add. Returns false
  /// if [id] is unknown or has been removed.
  bool setZIndex(String id, int zIndex) {
    final slot = _slotById[id];
    if (slot == null) return edges.setZIndex(id, zIndex);
    final stroke = _strokes[slot];
    if (stroke == null || !stroke.alive) return false;
    stroke.zIndex = zIndex;
    _paintOrder.reordered(slot);
    _changed();
    return true;
  }

  /// A live note's current text, or null if [id] is unknown, removed, or not
  /// a note.
  String? noteTextOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (stroke == null || !stroke.alive) return null;
    return stroke.kind == CanvasObjectKind.note ? stroke.text : null;
  }

  /// A live note's own text size in world units, or null when it has none stored or [id] is not a note.
  double? noteFontSizeOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (stroke == null || !stroke.alive) return null;
    return stroke.kind == CanvasObjectKind.note ? stroke.fontSize : null;
  }

  /// Replaces a live note's text in place. Returns false if [id] is unknown,
  /// removed, or not a note. The caller repaints with [CanvasDocument.refresh].
  bool setNoteText(String id, String text) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (stroke == null ||
        !stroke.alive ||
        stroke.kind != CanvasObjectKind.note) {
      return false;
    }
    stroke.text = text;
    _changed(stroke);
    return true;
  }

  /// A live note's style, or null when [id] is unknown, removed, or not a note.
  CanvasNoteStyle? noteStyleOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (stroke == null || !stroke.alive) return null;
    return stroke.kind == CanvasObjectKind.note ? stroke.noteStyle : null;
  }

  /// Restyles a live note in place; false if [id] is not one. The caller repaints with [CanvasDocument.refresh].
  bool setNoteStyle(String id, CanvasNoteStyle style) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (stroke == null ||
        !stroke.alive ||
        stroke.kind != CanvasObjectKind.note) {
      return false;
    }
    stroke.noteStyle = style;
    _changed(stroke);
    return true;
  }

  /// A live text box's content and style, or null if [id] is unknown, removed, or not a text box.
  ({String text, String size, String colorKey})? textBoxOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (stroke == null ||
        !stroke.alive ||
        stroke.kind != CanvasObjectKind.text) {
      return null;
    }
    return (
      text: stroke.text ?? '',
      size: stroke.textSize ?? canvasDefaultTextSize,
      colorKey: stroke.colorKey,
    );
  }

  /// Replaces a live text box's content and style in place; false if [id] is not one.
  /// The caller repaints with [CanvasDocument.refresh].
  bool setTextBox(
    String id, {
    required String text,
    required String size,
    required String colorKey,
  }) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (stroke == null ||
        !stroke.alive ||
        stroke.kind != CanvasObjectKind.text) {
      return false;
    }
    stroke
      ..text = text
      ..textSize = size
      ..colorKey = colorKey;
    _changed(stroke);
    return true;
  }

  /// A live shape's primitive and flips, or null if [id] is unknown, removed, or not a shape.
  ({CanvasShapeKind kind, bool flipX, bool flipY})? shapeOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    final kind = stroke?.shapeKind;
    if (stroke == null || !stroke.alive || kind == null) return null;
    return (kind: kind, flipX: stroke.flipX, flipY: stroke.flipY);
  }

  /// Redraws a live shape from its edited primitive and flips; false if [id] is not a shape.
  /// The caller repaints with [CanvasDocument.refresh].
  bool setShape(
    String id, {
    required CanvasShapeKind kind,
    required bool flipX,
    required bool flipY,
  }) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (stroke == null ||
        !stroke.alive ||
        stroke.kind != CanvasObjectKind.shape) {
      return false;
    }
    stroke
      ..shapeKind = kind
      ..flipX = flipX
      ..flipY = flipY;
    _changed(stroke);
    return true;
  }

  /// The lowest and highest `zIndex` this document currently holds live, or
  /// null if it holds nothing.
  ///
  /// Scans every loaded object, not only what [CanvasDocument.paintOrder]'s
  /// cull currently keeps: "bring to front" means in front of everything
  /// this client knows about, not only what fits on screen right now.
  /// Correctness for a concurrent reorder rests on the server's
  /// last-write-wins column, not on this being the true deployment-wide
  /// extreme - see `CanvasOpsController.bringToFront`'s own doc for why
  /// that is enough.
  (int min, int max)? get zIndexRange {
    int? lo;
    int? hi;
    for (final stroke in _strokes) {
      if (stroke == null || !stroke.alive) continue;
      // Every stroke still waiting on its commit sits at or above the placeholder z no server holds.
      if (stroke.zIndex >= provisionalLocalZIndex) continue;
      lo = lo == null ? stroke.zIndex : math.min(lo, stroke.zIndex);
      hi = hi == null ? stroke.zIndex : math.max(hi, stroke.zIndex);
    }
    return lo == null ? null : (lo, hi!);
  }

  /// The live frame [id] names, or null when it names none or that frame is gone or not a frame.
  CanvasStroke? _liveFrame(String? id) {
    final stroke =
        id == null || !_frameIds.contains(id) ? null : _strokeById(id);
    return stroke != null && stroke.alive ? stroke : null;
  }

  /// How many live frames [frame] sits in, which orders an inner frame above the one around it.
  /// Capped, so a malformed chain on the wire cannot loop.
  int _frameDepth(CanvasStroke frame) {
    var depth = 0;
    var current = frame;
    while (depth < _maxFrameChain) {
      final parent = _liveFrame(current.frameId);
      if (parent == null || identical(parent, frame)) break;
      depth++;
      current = parent;
    }
    return depth;
  }

  /// The frame a live object sits in, or null for none; an id naming a removed or missing frame counts as none.
  String? frameOf(String id) {
    final stroke = _strokeById(id);
    if (stroke == null || !stroke.alive) return null;
    return _liveFrame(stroke.frameId)?.id;
  }

  /// Puts a live object in [frameId] or, with null, out of any frame; false when [id] is unknown or removed.
  /// A frame's own nesting reorders it against the other frames. The caller repaints with [CanvasDocument.refresh].
  bool setFrameOf(String id, String? frameId) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (stroke == null || !stroke.alive) return false;
    if (stroke.frameId == frameId) return true;
    stroke.frameId = frameId;
    if (stroke.kind == CanvasObjectKind.frame) _paintOrder.markDirty();
    _changed(stroke);
    return true;
  }

  /// How many frames deep a live frame sits, the outermost being 1; 0 for anything that is not a live frame.
  int frameLevelOf(String id) =>
      _liveFrame(id) == null ? 0 : _frameDepth(_liveFrame(id)!) + 1;

  /// Every live frame's id, in no particular order.
  List<String> get liveFrameIds => [
        for (final id in _frameIds)
          if (_strokeById(id) case final stroke? when stroke.alive) id,
      ];

  /// The live frames' members, by frame id: each object under the frame it names.
  /// A plain scan, asked for once per drag or delete and never per frame.
  Map<String, List<String>> frameMembers() {
    final members = <String, List<String>>{};
    for (final stroke in _strokes) {
      if (stroke == null || !stroke.alive) continue;
      final frame = _liveFrame(stroke.frameId);
      if (frame != null) (members[frame.id] ??= <String>[]).add(stroke.id);
    }
    return members;
  }

  /// A live frame's title, or null when [id] is not a live frame.
  String? frameTitleOf(String id) {
    final stroke = _strokeById(id);
    final live = stroke != null && stroke.alive;
    return live && stroke.kind == CanvasObjectKind.frame
        ? stroke.text ?? ''
        : null;
  }

  /// A live frame's fill, or null when [id] is not a live frame.
  CanvasNoteStyle? frameStyleOf(String id) {
    final stroke = _strokeById(id);
    final live = stroke != null && stroke.alive;
    return live && stroke.kind == CanvasObjectKind.frame
        ? stroke.noteStyle
        : null;
  }

  /// Retitles and refills a live frame in place; false if [id] is not one.
  bool setFrameLook(String id,
      {required String title, required CanvasNoteStyle style}) {
    final stroke = _strokeById(id);
    if (stroke == null ||
        !stroke.alive ||
        stroke.kind != CanvasObjectKind.frame) {
      return false;
    }
    stroke
      ..text = title
      ..noteStyle = style;
    _changed(stroke);
    return true;
  }
}
