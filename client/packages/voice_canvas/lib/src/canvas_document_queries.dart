// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'canvas_document.dart';

/// The document's read-only spatial-index queries: the slot a live object
/// occupies, whether one is known or alive, and the per-kind live counts the
/// accessibility summary reads. Split from `canvas_document.dart` for the line
/// budget, as an `extension` in a `part of` file so it keeps access to the
/// private slot table without exposing it - the shape `CanvasDocumentSelection`
/// already uses.
extension CanvasDocumentQueries on CanvasDocument {
  /// Everyone who authored an object still on the board.
  Set<String> authorIds() => {
        for (final stroke in _strokes)
          if (stroke != null && stroke.alive && stroke.authorId != null)
            stroke.authorId!,
      };

  /// The stroke at [slot]. Only safe on a slot [paintOrder] just handed back;
  /// a slot from an arbitrary cull may have since been removed or killed, and
  /// [strokeIfAlive] is the one to use there.
  CanvasStroke strokeAt(int slot) => _strokes[slot]!;

  /// Paint order between two slots, bottom first: z-index, then the server's
  /// seq, then the slot, the same total order the server's (z_index, seq)
  /// gives, so ties never shuffle between frames or between clients.
  int comparePaintOrder(int a, int b) {
    final sa = _strokes[a]!;
    final sb = _strokes[b]!;
    final aFrame = sa.kind == CanvasObjectKind.frame;
    // Every frame sits below everything that is not one, and an inner frame above the one it sits in.
    if (aFrame != (sb.kind == CanvasObjectKind.frame)) return aFrame ? -1 : 1;
    if (aFrame) {
      final byDepth = _frameDepth(sa).compareTo(_frameDepth(sb));
      if (byDepth != 0) return byDepth;
    }
    final byZ = sa.zIndex.compareTo(sb.zIndex);
    if (byZ != 0) return byZ;
    final bySeq = sa.seq.compareTo(sb.seq);
    return bySeq != 0 ? bySeq : a.compareTo(b);
  }

  /// The stroke at [slot], or null if it was never a real object, has been
  /// removed, or failed to land.
  CanvasStroke? strokeIfAlive(int slot) {
    final stroke = _strokes[slot];
    return (stroke != null && stroke.alive) ? stroke : null;
  }

  /// The slot [id] currently occupies, or null if it is unknown or no longer alive.
  @visibleForTesting
  int? slotOf(String id) {
    final slot = _slotById[id];
    if (slot == null) return null;
    return (_strokes[slot]?.alive ?? false) ? slot : null;
  }

  /// The live object [id] as it is painted, or null.
  CanvasStroke? liveStroke(String id) {
    final slot = _slotById[id];
    return slot == null ? null : strokeIfAlive(slot);
  }

  /// The number the server gave the live object [id], or 0 for one it is not known to have.
  int liveSeq(String id) => liveStroke(id)?.seq ?? 0;

  bool knows(String id) => _slotById.containsKey(id) || edges.knows(id);

  /// True if [id] names a stroke this document currently shows as alive: it
  /// landed (or was drawn locally) and has not since been killed or removed.
  ///
  /// The distinction undo needs: a gesture's placement may have already
  /// failed for good by the time somebody undoes it, and a failed one needs
  /// no further removal, unlike a genuinely committed one.
  bool isAlive(String id) {
    final slot = _slotById[id];
    if (slot == null) return edges.isAlive(id);
    return _strokes[slot]?.alive ?? false;
  }

  /// True for a live image with no bitmap that has not failed to load: the
  /// one state worth fetching for. Asked of the document rather than
  /// remembered by the fetcher, because a removal, a restore and a hard reset
  /// each replace the stroke, and a remembered "already done" goes stale.
  bool imageAwaitsBitmap(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    return stroke != null &&
        stroke.alive &&
        stroke.kind == CanvasObjectKind.image &&
        stroke.image == null &&
        !stroke.imageLoadFailed;
  }

  /// Whether [id] is a live object currently holding a decoded bitmap.
  bool hasImageBitmap(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    return stroke != null && stroke.alive && stroke.image != null;
  }

  /// Ids of the live objects the last cull kept, so a bitmap cache can tell
  /// what is on screen from what is merely fetched.
  Set<String> get visibleIds => {
        for (final slot in scene.visible)
          if (strokeIfAlive(slot) case final stroke?) stroke.id,
      };

  /// Ids of the live objects in view with notes, images, shapes and text before drawings, each group in paint order: the order a person steps through them in.
  /// A fresh list, since [paintOrder] reuses its own; [limit] stops the walk once that many are found.
  List<String> visibleIdsInReadingOrder({int? limit}) {
    final order = paintOrder;
    final ids = <String>[];
    for (final boxes in const [true, false]) {
      for (final slot in order) {
        final stroke = _strokes[slot]!;
        if ((stroke.kind != CanvasObjectKind.stroke) != boxes) continue;
        ids.add(stroke.id);
        if (ids.length == limit) return ids;
      }
    }
    // Edges step last, so a keyboard user reaches a connection after the objects it joins.
    final view = worldView;
    for (final edge in edges.inPaintOrder) {
      if (ids.length == limit) break;
      if (edges.routeOf(edge) != null && edges.hullOf(edge).overlaps(view)) {
        ids.add(edge.id);
      }
    }
    return ids;
  }

  /// The boxes of the live notes, images, shapes and text in view, bar [exceptId]: the edges a drag snaps to.
  List<ui.Rect> visibleBoxRects({String? exceptId}) => [
        for (final slot in scene.visible)
          if (strokeIfAlive(slot) case final stroke?
              when stroke.kind != CanvasObjectKind.stroke &&
                  stroke.id != exceptId)
            ui.Rect.fromLTWH(stroke.x, stroke.y, stroke.w, stroke.h),
      ];

  /// The on-screen images that still wait for a bitmap, with the attachment
  /// to fetch for each: what a pan inside an already fetched region needs to
  /// bring back an image evicted while it was off screen.
  List<({String id, String attachmentId})> get visibleImagesAwaitingBitmap => [
        for (final slot in scene.visible)
          if (strokeIfAlive(slot) case final stroke?)
            if (!_outside.contains(stroke.id) &&
                imageAwaitsBitmap(stroke.id) &&
                stroke.attachmentId != null)
              (id: stroke.id, attachmentId: stroke.attachmentId!),
      ];

  /// Every on-screen emoji stamp, whether or not it has a bitmap yet, and the emoji each one names.
  List<({String id, String emoji})> get visibleEmojiStamps => [
        for (final slot in scene.visible)
          if (strokeIfAlive(slot) case final stroke?)
            if (stroke.kind == CanvasObjectKind.emoji && stroke.text != null)
              (id: stroke.id, emoji: stroke.text!),
      ];

  /// Every tile the last cull kept, with its box and what the app fills it with, in paint order.
  List<({String id, ui.Rect rect, String tileKey})> get visibleTiles {
    final slots = [
      for (final slot in scene.visible)
        if (strokeIfAlive(slot) case final stroke?
            when stroke.kind == CanvasObjectKind.tile &&
                stroke.tileKey != null &&
                !_outside.contains(stroke.id))
          slot,
    ]..sort(comparePaintOrder);
    return [
      for (final slot in slots)
        (
          id: _strokes[slot]!.id,
          rect: ui.Rect.fromLTWH(
            _strokes[slot]!.x,
            _strokes[slot]!.y,
            _strokes[slot]!.w,
            _strokes[slot]!.h,
          ),
          tileKey: _strokes[slot]!.tileKey!,
        ),
    ];
  }

  /// The on-screen emoji stamps with no bitmap yet, and the emoji each one names.
  List<({String id, String emoji})> get visibleEmojiAwaitingBitmap => [
        for (final slot in scene.visible)
          if (strokeIfAlive(slot) case final stroke?)
            if (stroke.kind == CanvasObjectKind.emoji &&
                stroke.image == null &&
                !stroke.imageLoadFailed &&
                stroke.text != null)
              (id: stroke.id, emoji: stroke.text!),
      ];

  /// Every live slot inside [world] (padded for ink width), in paint order.
  List<int> orderedSlotsIn(ui.Rect world) {
    final pad = cullPad;
    final out = CullResult();
    scene.queryRect(
      world.left - pad,
      world.top - pad,
      world.right + pad,
      world.bottom + pad,
      out,
    );
    final slots = [
      for (final slot in out.slots)
        if (strokeIfAlive(slot) != null) slot,
    ]..sort(comparePaintOrder);
    return slots;
  }

  /// The on-screen images that hold a bitmap, so a zoom can tell which are
  /// now drawn larger than they were decoded.
  List<({String id, String attachmentId})> get visibleImagesHoldingBitmap => [
        for (final slot in scene.visible)
          if (strokeIfAlive(slot) case final stroke?)
            if (stroke.kind == CanvasObjectKind.image &&
                stroke.image != null &&
                stroke.attachmentId != null)
              (id: stroke.id, attachmentId: stroke.attachmentId!),
      ];

  /// The attachment [id] names, or null for any other object.
  String? attachmentIdOf(String id) {
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    return stroke != null && stroke.alive ? stroke.attachmentId : null;
  }

  /// Live object counts by kind, across the whole document rather than only
  /// what the last cull kept - the one query the accessibility summary
  /// needs and nothing else here does, so it is a scan rather than a
  /// maintained counter. Cheap even at the channel's own object ceiling (the
  /// server itself measured a plain scan at 20,000 rows as 1.56ms), and it
  /// is only ever asked for when a screen-reader user opens the activity
  /// panel, never once per frame the way [objectCount] is.
  ({int strokes, int images, int notes, int shapes, int texts, int tiles})
      get liveCountsByKind {
    var strokes = 0;
    var images = 0;
    var notes = 0;
    var shapes = 0;
    var texts = 0;
    var tiles = 0;
    for (final stroke in _strokes) {
      if (stroke == null || !stroke.alive) continue;
      switch (stroke.kind) {
        case CanvasObjectKind.image:
        case CanvasObjectKind.emoji:
          images++;
        case CanvasObjectKind.note:
          notes++;
        case CanvasObjectKind.shape:
          shapes++;
        case CanvasObjectKind.text:
          texts++;
        case CanvasObjectKind.tile:
          tiles++;
        case CanvasObjectKind.stroke:
          strokes++;
        case CanvasObjectKind.edge:
        case CanvasObjectKind.frame:
          break;
      }
    }
    return (
      strokes: strokes,
      images: images,
      notes: notes,
      shapes: shapes,
      texts: texts,
      tiles: tiles,
    );
  }

  /// The union of every live object's box, or null with nothing drawn -
  /// what "Recenter" fits the camera to instead of resetting to the world
  /// origin. A plain scan for the same reason [liveCountsByKind] is: asked
  /// for once per Recenter tap, never once per frame.
  Rect? get contentBounds {
    Rect? bounds;
    for (final stroke in _strokes) {
      if (stroke == null || !stroke.alive) continue;
      final box = Rect.fromLTWH(stroke.x, stroke.y, stroke.w, stroke.h);
      bounds = bounds?.expandToInclude(box) ?? box;
    }
    return bounds;
  }

  /// A snapshot taken after an id's removal that still lists the id says it was restored since.
  /// One taken at the removal's own seq reflects the removal, so it cannot be a restore.
  bool _restoredBefore(String id, int? snapshotSeq) {
    final removedAt = _removed.seqOf(id);
    return snapshotSeq != null && removedAt != null && snapshotSeq > removedAt;
  }

  bool _alreadyReflected(int seq) {
    final reflected = reflectedSeq;
    return reflected != null && seq > 0 && seq <= reflected;
  }

  CanvasStroke? _strokeById(String id) {
    final slot = _slotById[id];
    return slot == null ? null : _strokes[slot];
  }

  /// Takes the snapshot's box and text; true when that changed how [existing] paints.
  bool _overwriteFrom(CanvasStroke existing, CanvasStrokeInput input) {
    final version = existing.paintVersion;
    if (elevatedObjectId.value != existing.id) {
      moveObject(existing.id, input.x, input.y, input.w, input.h);
    }
    var restyled = false;
    if (existing.kind == CanvasObjectKind.note &&
        input.text != null &&
        existing.text != input.text) {
      existing.text = input.text;
      restyled = true;
    }
    if (existing.kind == CanvasObjectKind.note &&
        existing.noteStyle != input.noteStyle) {
      existing.noteStyle = input.noteStyle;
      restyled = true;
    }
    if (existing.kind == CanvasObjectKind.text &&
        input.text != null &&
        (existing.text != input.text ||
            existing.textSize != input.textSize ||
            existing.colorKey != input.colorKey)) {
      existing
        ..text = input.text
        ..textSize = input.textSize
        ..colorKey = input.colorKey;
      restyled = true;
    }
    if (existing.kind == CanvasObjectKind.frame &&
        (existing.text != input.text ||
            existing.noteStyle != input.noteStyle)) {
      existing
        ..text = input.text
        ..noteStyle = input.noteStyle;
      restyled = true;
    }
    if (existing.frameId != input.frameId) {
      if (existing.kind == CanvasObjectKind.frame) _paintOrder.markDirty();
      existing.frameId = input.frameId;
      restyled = true;
    }
    return restyled || existing.paintVersion != version;
  }

  /// Frees objects without tombstoning them: a snapshot that lacks an object
  /// this document still shows says the document drifted, not that a later
  /// read must refuse the id.
  void dropObjects(Iterable<String> ids) {
    for (final id in ids) {
      edges.objectDropped(id);
      final slot = _slotById.remove(id);
      if (slot != null) _freeSlot(slot);
    }
  }

  /// Every live object's id, box and seq, for reconciling against a snapshot.
  Iterable<({String id, int seq, ui.Rect box})> liveObjects() sync* {
    for (final stroke in _strokes) {
      if (stroke == null || !stroke.alive) continue;
      yield (
        id: stroke.id,
        seq: stroke.seq,
        box: ui.Rect.fromLTWH(stroke.x, stroke.y, stroke.w, stroke.h),
      );
    }
    for (final edge in edges.inPaintOrder) {
      yield (id: edge.id, seq: edge.seq, box: edges.hullOf(edge));
    }
  }
}
