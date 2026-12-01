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
  /// An id the server no longer has was deleted elsewhere and counts as done.
  Future<({bool ok, List<api.CanvasObject> rows})> _purge(
    List<String> ids,
    String errorMessage,
  ) async {
    final rows = <api.CanvasObject>[];
    final unfinished = [...ids];
    try {
      for (final id in ids) {
        try {
          rows.add(
            await retryCanvasRequest(
              () => client.purgeCanvasObject(channelId, id),
              giveUp: () => _disposed,
            ),
          );
        } on api.NotFoundException catch (error, stack) {
          api.AppLog.swallowed(
            api.LogTag.ui,
            'Already deleted by another client; nothing to undo',
            error,
            stack,
          );
        }
        unfinished.remove(id);
      }
    } on api.ApiException {
      onError(errorMessage);
      _rereadRegion(unfinished);
      return (ok: false, rows: rows);
    }
    return (ok: true, rows: rows);
  }

  /// Places the deleted rows again as new objects, which is all an undo of a delete can do.
  Future<_RedoEntry?> _undoPurge(_PurgeEntry entry) async {
    try {
      for (final object in _frameFirst(entry.objects)) {
        final id = newCanvasObjectId();
        final props = _propsInPlacedFrame(object.props, entry.placedAs);
        final placed = await _sendOp(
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
        entry.objects.remove(object);
        entry.placedIds.add(id);
        entry.placedAs[object.id] = id;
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

  Future<_UndoEntry?> _redoPurge(List<String> ids) async {
    final removable = [
      for (final id in ids)
        if (!isLocked(id)) id,
    ];
    for (final id in removable) {
      if (document.isAlive(id)) document.removeObject(id);
    }
    document.refresh();
    final purged = await _purge(removable, 'That could not be redone.');
    if (!purged.ok) return null;
    return purged.rows.isEmpty ? const _NoUndo() : _PurgeEntry(purged.rows);
  }
}
