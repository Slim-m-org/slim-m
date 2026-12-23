// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'canvas_ops_controller.dart';

/// A delete the server has already made final; undo places these rows again.
class _PurgeEntry extends _UndoEntry {
  _PurgeEntry(this.objects);

  final List<api.CanvasObject> objects;

  /// Ids of rows an earlier, half-failed undo already placed, so a retry does not place them twice.
  final List<String> placedIds = [];

  /// Each row's id before the delete and the id it was placed under, which a member's `frame_id` follows.
  final Map<String, String> placedAs = {};
}

/// Re-applies an undone delete by deleting the objects the undo placed again.
class _RedoPurge extends _RedoEntry {
  _RedoPurge(this.objectIds);

  final List<String> objectIds;
}

/// Delete is always for good, so undo is the client re-creating its own copy of the row.
extension CanvasOpsControllerPurge on CanvasOpsController {
  /// Deletes [ids] for good one by one; the rows come back in [rows] so a delete can be undone.
  /// An id the server no longer has was deleted elsewhere and counts as done, unless an earlier try here may have done it: then its row is the one in [copies].
  /// [onceMore] is for one that landed again behind its delete, whose row an undo holds; deleted again by the person it adds one only if it says something else.
  Future<({bool ok, List<api.CanvasObject> rows})> _purge(
    List<String> ids,
    String errorMessage, {
    Map<String, api.CanvasObject> copies = const {},
    bool onceMore = false,
    bool Function()? giveUp,
  }) async {
    final dropped = _dropTyped(ids);
    // The editors of earlier ones are closed by now, so only text still on its way needs to know.
    _deleted.removeWhere(
      (id, _) => typed?.onItsWay(id) == null && !_placing.contains(id),
    );
    for (final id in ids) {
      _deleted.putIfAbsent(id, () => null);
    }
    final rows = <api.CanvasObject>[];
    final unfinished = [...ids];
    try {
      for (final id in ids) {
        void done(api.CanvasObject row) {
          final held = _deleted[id];
          if (held != null && (onceMore || _sameRow(held, row))) return;
          rows.add(row);
          _deleted[id] = row;
        }

        var tries = 0;
        try {
          final row = await retryCanvasRequest(() {
            tries++;
            return client.purgeCanvasObject(channelId, id);
          }, giveUp: giveUp ?? () => _disposed);
          done(row);
        } on api.NotFoundException catch (error, stack) {
          final copy = tries > 1 ? copies[id] : null;
          if (copy != null) done(copy);
          api.AppLog.swallowed(
            api.LogTag.ui,
            'delete a canvas object: it was gone already',
            error,
            stack,
          );
        }
        unfinished.remove(id);
      }
    } on api.ApiException {
      unfinished.forEach(_deleted.remove);
      if (document.isDisposed) return (ok: false, rows: rows);
      onError(errorMessage);
      _rereadRegion(unfinished, {
        for (final id in unfinished) id: ?dropped[id],
      });
      return (ok: false, rows: rows);
    }
    return (ok: true, rows: rows);
  }

  static bool _sameRow(api.CanvasObject a, api.CanvasObject b) =>
      (a.x, a.y, a.w, a.h) == (b.x, b.y, b.w, b.h) &&
      jsonEncode(a.props) == jsonEncode(b.props);

  Map<String, api.CanvasObject> _copiesOf(Iterable<String> ids) => {
    for (final id in ids) id: ?canvasObjectCopy(document, id),
  };

  /// Deletes [id] once more, after a placement of it landed behind the delete; tried until [stopped] even once the pane is closed.
  Future<void> deleteLanded(String id, {bool Function()? stopped}) async {
    if (!document.isDisposed && document.isAlive(id)) {
      document
        ..removeObject(id)
        ..refresh();
    }
    final purged = await _purge(
      [id],
      'That could not be deleted.',
      onceMore: true,
      giveUp: stopped,
    );
    if (purged.rows.isNotEmpty) _pushUndo(_PurgeEntry(purged.rows));
  }

  /// Places the deleted rows again as new objects, which is all an undo of a delete can do.
  Future<_RedoEntry?> _undoPurge(_PurgeEntry entry) async {
    try {
      for (final object in _frameFirst(entry.objects)) {
        // Kept for the next try, since this one may land without a reply.
        final id = entry.placedAs.putIfAbsent(object.id, newCanvasObjectId);
        final props = _propsInPlacedFrame(object.props, entry.placedAs);
        final api.CanvasObject? placed;
        try {
          placed = await _placeForUndo(
            id,
            (_) => client.placeCanvasObject(
              channelId,
              id: id,
              kind: object.kind,
              x: object.x,
              y: object.y,
              w: object.w,
              h: object.h,
              props: props,
            ),
          );
        } on api.ApiException catch (error) {
          // Landed after all and was taken away since, so that id is spent.
          if (error is api.ConflictException || document.wasRemoved(id)) {
            entry.placedAs.remove(object.id);
          }
          rethrow;
        }
        entry.objects.remove(object);
        entry.placedIds.add(id);
        if (placed == null || document.isDisposed) continue;
        final input = canvasStrokeInputFrom(placed);
        if (input == null) continue;
        document
          ..applyPlaced(input)
          ..refresh();
        onObjectPlaced?.call(placed);
      }
    } on api.ApiException {
      onError('That could not be undone.');
      return null;
    }
    return _RedoPurge(entry.placedIds);
  }

  /// Places one object of an undo; null when the person deleted it before the server answered, which is made good here.
  Future<api.CanvasObject?> _placeForUndo(
    String id,
    Future<api.CanvasObject> Function(String opId) place,
  ) async {
    _placing.add(id);
    try {
      final placed = await _sendOp(
        place,
        // Another try would bring back what was heard to be taken away since.
        giveUp: () => _disposed || deletedHere(id) || document.wasRemoved(id),
      );
      if (!deletedHere(id)) return placed;
      await deleteLanded(id);
    } on api.ApiException {
      if (!deletedHere(id)) rethrow;
      // A try may have landed behind the delete.
      await deleteLanded(id);
    } finally {
      _placing.remove(id);
    }
    return null;
  }

  /// [rows] with every frame before what it holds, which is the order the server can take them in.
  List<api.CanvasObject> _frameFirst(List<api.CanvasObject> rows) {
    final byId = {for (final row in rows) row.id: row};
    int depth(api.CanvasObject row) {
      var levels = 0;
      var parent = byId[row.props[canvasFrameKey]];
      while (parent != null && levels <= maxFrameDepth) {
        levels++;
        parent = byId[parent.props[canvasFrameKey]];
      }
      return levels;
    }

    return [...rows]..sort((a, b) => depth(a).compareTo(depth(b)));
  }

  /// [props] with its `frame_id` following the frame it was placed again as, kept when that frame is still live and dropped when it is not.
  Map<String, dynamic> _propsInPlacedFrame(
    Map<String, dynamic> props,
    Map<String, String> placedAs,
  ) {
    final frame = props[canvasFrameKey];
    if (frame is! String) return props;
    final next = placedAs[frame] ?? (document.isAlive(frame) ? frame : null);
    return {...props, canvasFrameKey: next}..removeWhere((_, v) => v == null);
  }

  /// Draws strokes an undo took back unsaved, under new ids since a try of the old ones may still land; returns those.
  List<String> _drawAgain(Iterable<api.CanvasObject> strokes) {
    if (document.isDisposed) return const [];
    final ids = <String>[];
    for (final stroke in strokes) {
      final id = newCanvasObjectId();
      final props = _propsInPlacedFrame(stroke.props, const {});
      final shown = canvasStrokeInputFrom(
        api.CanvasObject(
          id: id,
          kind: stroke.kind,
          zIndex: stroke.zIndex,
          x: stroke.x,
          y: stroke.y,
          w: stroke.w,
          h: stroke.h,
          props: props,
          authorId: stroke.authorId,
          seq: 0,
          createdAt: 0,
        ),
      );
      if (shown == null) continue;
      ids.add(id);
      document.applyPlaced(shown);
      commits.add(
        CanvasCommit(
          id: id,
          x: stroke.x,
          y: stroke.y,
          w: stroke.w,
          h: stroke.h,
          props: props,
        ),
      );
    }
    document.refresh();
    return ids;
  }

  Future<_UndoEntry?> _redoPurge(List<String> ids) async {
    final removable = [
      for (final id in ids)
        if (!isLocked(id)) id,
    ];
    final copies = _copiesOf(removable);
    for (final id in removable) {
      if (document.isAlive(id)) document.removeObject(id);
    }
    document.refresh();
    final purged = await _purge(
      removable,
      'That could not be redone.',
      copies: copies,
    );
    if (!purged.ok) return null;
    return purged.rows.isEmpty ? const _NoUndo() : _PurgeEntry(purged.rows);
  }
}
