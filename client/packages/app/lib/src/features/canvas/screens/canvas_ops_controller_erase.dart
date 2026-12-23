// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
part of 'canvas_ops_controller.dart';

/// The eraser's sweep and its batched removal, and the clear that empties the board.
extension CanvasOpsControllerErase on CanvasOpsController {
  /// Erases the topmost ink or shape under [world] the caller may erase, and removes it from view at once.
  /// Scoped at hit-test time so a drag never picks up what the server would refuse; [endErase] submits the drag as one op.
  void onErasePoint(
    Offset world, {
    required bool manageCanvas,
    required String? selfId,
    bool touch = false,
  }) {
    final from = _lastErase;
    _lastErase = world;
    for (final point in _sweepPoints(from, world)) {
      _eraseAt(point, manageCanvas: manageCanvas, selfId: selfId, touch: touch);
    }
  }

  /// The samples a pointer crossed between two events, so a fast sweep
  /// cannot step over a thin stroke the way sampling only its endpoints does.
  static Iterable<Offset> _sweepPoints(Offset? from, Offset to) {
    if (from == null) return [to];
    final steps = ((to - from).distance / _sweepStepPx).ceil().clamp(1, 64);
    return [for (var i = 1; i <= steps; i++) Offset.lerp(from, to, i / steps)!];
  }

  void _eraseAt(
    Offset world, {
    required bool manageCanvas,
    required String? selfId,
    required bool touch,
  }) {
    // Legacy content past the board is hidden by its clip, so a press there must not reach it.
    if (!document.acceptsPlacementAt(world)) return;
    bool allowed(CanvasStroke stroke) =>
        !isLocked(stroke.id) &&
        (manageCanvas ||
            (stroke.authorId != null && stroke.authorId == selfId));
    final id = hitTestTopmost(
      document,
      world,
      touch: touch,
      allowed: allowed,
      fallThrough: true,
      accepts: CanvasOpsController._isInk,
    );
    if (id == null || _dragBatch.contains(id)) return;
    // A long stroke was saved in pieces; the whole mark goes with the one touched.
    for (final member in document.groupOf(id)) {
      final author = document.authorIdOf(member);
      final mine = manageCanvas || (author != null && author == selfId);
      if (isLocked(member) || !mine || !_dragBatch.add(member)) continue;
      document.removeObject(member);
    }
    document.refresh();
    if (_dragBatch.length >= maxRemoveIdsPerOp) unawaited(_flushErase());
  }

  /// Removes [ids] in ops of at most [maxRemoveIdsPerOp]. `opIds` names only
  /// the ops that removed something, since a no-op has nothing to restore.
  Future<({bool ok, List<String> opIds})> _submitRemove(
    List<String> ids, {
    String errorMessage = 'That stroke could not be erased.',
  }) async {
    final dropped = _dropTyped(ids);
    final opIds = <String>[];
    var affected = 0;
    try {
      for (var i = 0; i < ids.length; i += maxRemoveIdsPerOp) {
        final chunk = ids.sublist(
          i,
          math.min(i + maxRemoveIdsPerOp, ids.length),
        );
        final result = await _sendOp(
          (id) => client.submitCanvasOp(
            channelId,
            id: id,
            kind: 'remove',
            objectIds: chunk,
          ),
        );
        document.confirmRemoved(chunk, result.op.seq);
        if (result.op.affected > 0) opIds.add(result.op.id);
        affected += result.op.affected;
      }
    } on api.ApiException {
      onError(errorMessage);
      _rereadRegion(ids, dropped);
      return (ok: false, opIds: opIds);
    }
    // Locked or already-gone ids were skipped server-side, so they may not be hidden here.
    if (affected < ids.length) {
      _rereadRegion(ids, dropped, true);
    }
    return (ok: true, opIds: opIds);
  }

  /// Reads [ids] again after a removal that did not happen, and gives back the typed text [dropped] for it.
  ///
  /// With [mayBeGone] an object that is still missing then was removed after all, and its text stays dropped.
  void _rereadRegion(
    List<String> ids, [
    Map<String, CanvasTyped> dropped = const {},
    bool mayBeGone = false,
  ]) {
    document.forgetRemoved(ids);
    final reread = onRemoveFailed?.call() ?? Future<void>.value();
    unawaited(reread.whenComplete(() => _keepTyped(dropped, mayBeGone)));
  }

  /// Throws away the typed text of [ids], which this person is removing, and returns it in case they stay.
  Map<String, CanvasTyped> _dropTyped(Iterable<String> ids) => {
    for (final id in ids) id: ?typed?.forget(id),
  };

  /// Lets dropped text come back to an editor.
  void _keepTyped(Map<String, CanvasTyped> dropped, bool mayBeGone) {
    for (final MapEntry(key: id, value: text) in dropped.entries) {
      if (mayBeGone && !document.isAlive(id)) continue;
      typed?.keep(id, text);
    }
    if (dropped.isNotEmpty && !document.isDisposed) document.refresh();
  }

  /// Erases one edge for good measure of undo: hidden at once, removed on the server, restorable.
  Future<bool> eraseEdge(String objectId) async {
    if (isLocked(objectId) || !document.edges.isAlive(objectId)) return false;
    document
      ..removeObject(objectId)
      ..refresh();
    return eraseHiddenEdge(objectId);
  }

  /// Erases an edge already off the board, also one deleted before the server had it.
  Future<bool> eraseHiddenEdge(String objectId) async {
    final removed = await _submitRemove([
      objectId,
    ], errorMessage: 'That connection could not be deleted.');
    if (!removed.ok) return false;
    if (removed.opIds.isNotEmpty) {
      _pushUndo(_EraseEntry(removed.opIds, [objectId]));
    }
    return true;
  }

  /// Submits what the drag collected as one op, cancelling from the placement queue any self-drawn id not yet confirmed.
  Future<void> endErase() {
    _lastErase = null;
    return _flushErase();
  }

  Future<void> _flushErase() async {
    if (_dragBatch.isEmpty) return;
    final ids = _dragBatch.toList(growable: false);
    _dragBatch.clear();
    final immediate = <String>[
      for (final id in ids)
        if (commits.undoPlacement(id) == UndoPlacementOutcome.unresolved) id,
    ];
    if (immediate.isEmpty) return;
    final removed = await _submitRemove(immediate);
    if (removed.opIds.isNotEmpty) {
      _pushUndo(_EraseEntry(removed.opIds, immediate));
    }
  }

  /// The erase pointer was cancelled by the system: what it hid comes back from the server and nothing is removed.
  void cancelErase() {
    if (_dragBatch.isEmpty) return;
    final ids = _dragBatch.toList(growable: false);
    _dragBatch.clear();
    document.forgetRemoved(ids);
    unawaited(onRemoveFailed?.call());
  }

  /// Clears what the board holds as the person presses, which is what [fence] reads: anything made while this waits stays.
  /// Text still on its way goes too once it is saved, so an undo brings it back with the rest; a new box typed in again since stays.
  Future<void> clearBoard(
    Future<int?> Function() fence, {
    api.CanvasClearScope scope = api.CanvasClearScope.everything,
  }) async {
    final done = Completer<void>();
    final before = _clearing;
    final clearing = _clearing = done.future;
    try {
      final waiting = _typedSaved();
      final beforeSeq = await fence();
      if (beforeSeq == null) {
        onError('The canvas could not be cleared.');
        return;
      }
      final late = await waiting;
      // One at a time, so each is a whole step to undo.
      await before;
      await clear(beforeSeq, scope: scope, late: late);
    } finally {
      if (identical(_clearing, clearing)) _clearing = null;
      done.complete();
    }
  }

  /// The objects of [late] a clear of [scope] would take, had they been placed by [beforeSeq].
  List<String> _placedLate(
    TextAnswers<CanvasTyped> late,
    int beforeSeq,
    api.CanvasClearScope scope,
  ) {
    final kinds = canvasKindsOf(scope);
    bool inScope(CanvasObjectKind kind, String? authorId) =>
        (scope.kinds.isEmpty || kinds.contains(kind)) &&
        (scope.authorId == null || scope.authorId == authorId);
    bool counts(CanvasTyped typed) {
      // Once the board is gone only what was typed can say, and whatever was new is this person's own.
      if (document.isDisposed) {
        return typed.isNew &&
            inScope(typed.kind, client.session.tokens?.userId);
      }
      final held = document.liveStroke(typed.objectId);
      return held != null &&
          held.seq > beforeSeq &&
          inScope(held.kind, held.authorId) &&
          !isLocked(held.id);
    }

    return [
      for (final typed in [
        ...late.saved,
        // It landed only if the board shows it; without a board the person still has it to save.
        if (!document.isDisposed) ...late.refused,
      ])
        if (counts(typed)) typed.objectId,
    ];
  }

  /// Clears every object placed at or before [beforeSeq] (see `CanvasSync.asOfSeq`), and what of [late] was placed after it, as one [undo] step.
  /// Returns whether the request succeeded; a clear that touched nothing succeeds and pushes no undo entry.
  Future<bool> clear(
    int beforeSeq, {
    api.CanvasClearScope scope = api.CanvasClearScope.everything,
    TextAnswers<CanvasTyped>? late,
  }) async {
    try {
      final result = await _sendOp(
        (id) => client.submitCanvasOp(
          channelId,
          id: id,
          kind: scope.isEverything ? 'clear' : 'clear_scoped',
          beforeSeq: beforeSeq,
          clearScope: scope,
        ),
      );
      // The clear's own frame removes the objects: it names the locked ones the server spared, which this reply does not.
      final opIds = [if (result.op.affected > 0) result.op.id];
      final placed = late == null
          ? const <String>[]
          : _placedLate(late, beforeSeq, scope);
      if (placed.isNotEmpty) {
        if (!document.isDisposed) {
          placed.forEach(document.removeObject);
          document.refresh();
        }
        const message = 'The canvas could not be cleared.';
        final removed = await _submitRemove(placed, errorMessage: message);
        opIds.addAll(removed.opIds);
      }
      if (opIds.isNotEmpty) _pushUndo(_EraseEntry(opIds));
      return true;
    } on api.BadRequestException {
      onError(
        scope.isEverything
            ? 'The canvas could not be cleared.'
            : 'This server cannot clear by type yet.',
      );
      return false;
    } on api.ApiException {
      onError('The canvas could not be cleared.');
      return false;
    }
  }
}

/// One edge edit and the props it replaced, which an undo writes back.
class _EdgeEditEntry extends _UndoEntry {
  _EdgeEditEntry(this.objectId, this.inverse);

  final String objectId;
  final Map<String, Object?> inverse;
}

/// The props an undone edge edit left, which a redo writes again.
class _RedoEdgeEdit extends _RedoEntry {
  _RedoEdgeEdit(this.objectId, this.change);

  final String objectId;
  final Map<String, Object?> change;
}

/// Editing a placed edge (decision 0137), sharing the undo ledger the other gestures use.
extension CanvasOpsControllerEdges on CanvasOpsController {
  /// Applies [change] to the edge at once and sends it: an absent key keeps its value and null deletes it.
  /// Returns whether anything changed; one undo entry per call.
  Future<bool> editEdge(String objectId, Map<String, Object?> change) async {
    if (isLocked(objectId)) return false;
    final inverse = await _edgeEditTo(
      objectId,
      change,
      'That connection could not be edited.',
    );
    if (inverse == null || inverse.isEmpty) return false;
    _pushUndo(_EdgeEditEntry(objectId, inverse));
    return true;
  }

  Future<_RedoEntry?> _undoEdgeEdit(
    String objectId,
    Map<String, Object?> inverse,
  ) async {
    final change = await _edgeEditTo(
      objectId,
      inverse,
      'That could not be undone.',
    );
    return change == null ? null : _RedoEdgeEdit(objectId, change);
  }

  Future<_UndoEntry?> _redoEdgeEdit(
    String objectId,
    Map<String, Object?> change,
  ) async {
    final inverse = await _edgeEditTo(
      objectId,
      change,
      'That could not be redone.',
    );
    return inverse == null ? null : _EdgeEditEntry(objectId, inverse);
  }

  /// Writes [change] locally first and returns the props that put it back, or null when the edge is gone or the request failed (old props restored).
  Future<Map<String, Object?>?> _edgeEditTo(
    String objectId,
    Map<String, Object?> change,
    String errorMessage,
  ) async {
    final edges = document.edges;
    final held = edges.liveEdge(objectId)?.spec.toProps();
    if (held == null) return _gone();
    final inverse = {for (final key in change.keys) key: held[key]};
    if (!edges.applyEdited(objectId, change)) return const {};
    try {
      await _sendEdit(objectId, change);
    } on api.ApiException catch (error) {
      edges.applyEdited(objectId, inverse);
      _settleUnknownOutcome(error);
      _reportHistoryFailure(error, errorMessage);
      return null;
    }
    return inverse;
  }
}
