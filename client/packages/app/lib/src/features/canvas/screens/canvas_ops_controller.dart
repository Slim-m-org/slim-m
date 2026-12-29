// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Mints canvas mutation ops - remove, clear, restore, move, reorder, edit - and
/// the undo ledger that reverses them.
///
/// Plain Dart, like `CanvasSync`: nothing here is observed inside a frame,
/// so it stays off Riverpod, and it never reaches back into the widget tree
/// except through [onError].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../ids.dart';
import '../providers/canvas_rights.dart';
import 'canvas_commit_queue.dart';
import 'canvas_frame_ops.dart';
import 'canvas_history.dart';
import 'canvas_history_step.dart';
import '../widgets/canvas_clear_scope.dart';
import '../widgets/canvas_note_sizing.dart';
import '../providers/canvas_object_op_chain.dart';
import '../providers/canvas_object_copies.dart';
import '../providers/canvas_object_inputs.dart';
import '../providers/canvas_text_props.dart';
import '../providers/canvas_typed_text.dart';
import '../providers/text_outbox.dart';
import '../widgets/canvas_text_content.dart';
import 'canvas_retry.dart';

/// Bring-to-front/send-to-back: split out once resize joined this file and
/// pushed it over the 500-line hard limit. A part, not a sibling library,
/// for the same reason `client_canvas.dart` is one of `client.dart`'s: it
/// reaches this file's private undo stack and document, and Dart privacy is
/// library-scoped, not file-scoped.
part 'canvas_ops_controller_reorder.dart';

/// The select tool: drag, resize, and their shared move commit. Split out
/// once the elevation-shadow wiring pushed this file back toward the
/// 500-line hard limit a second time, the same reason and the same shape
/// `canvas_ops_controller_reorder.dart` already split off.
part 'canvas_ops_controller_select.dart';

/// Editing a note's text, and the undo entry that reverses it.
part 'canvas_ops_controller_edit.dart';

/// Moving several objects at once as one undo step.
part 'canvas_ops_controller_group.dart';

/// The eraser's sweep and its batched removal, the clear, and the edits of connections.
part 'canvas_ops_controller_erase.dart';

/// Delete, which is always for good, and the undo that places its rows again.
part 'canvas_ops_controller_purge.dart';

/// How far apart the eraser tests along a sweep, under a thin stroke's reach.
const double _sweepStepPx = 4;

/// The event frame's own bound (`MAX_REMOVE_IDS_PER_OP` server-side), so a
/// single erase drag never collects more than one op can carry.
@visibleForTesting
const int maxRemoveIdsPerOp = 64;

sealed class _UndoEntry {
  const _UndoEntry();
}

class _DrawEntry extends _UndoEntry {
  _DrawEntry(this.objectIds);

  final List<String> objectIds;

  /// Copies of what an undo took back before the server had it, kept here so a retry of a half-failed one still has them.
  final Map<String, api.CanvasObject> unsaved = {};
}

class _EraseEntry extends _UndoEntry {
  _EraseEntry(this.opIds, [this.objectIds = const <String>[]]);

  /// One per 64-id chunk the erase was split into; a restore drains it.
  final List<String> opIds;

  /// Empty for a clear, whose reach is a seq fence, so it cannot be redone.
  final List<String> objectIds;
}

sealed class _RedoEntry {
  const _RedoEntry();
}

/// Re-applies an undone draw by restoring the remove op that undid it, and drawing again what was never saved.
class _RedoRestore extends _RedoEntry {
  _RedoRestore(this.opIds, this.objectIds, this.unsaved);

  final List<String> opIds;
  final List<String> objectIds;
  final Iterable<api.CanvasObject> unsaved;
}

/// Re-applies an undone erase by removing the same objects again.
class _RedoRemove extends _RedoEntry {
  _RedoRemove(this.objectIds);

  final List<String> objectIds;
}

/// A history step that succeeded and has no opposite to remember.
class _NoRedo extends _RedoEntry {
  const _NoRedo();
}

/// A history step that found nothing left to reverse, so the next one runs.
class _Skipped extends _RedoEntry {
  const _Skipped();
}

class _NoUndo extends _UndoEntry {
  const _NoUndo();
}

/// A step a feature outside this library defined, which reverses and re-applies itself.
class _StepEntry extends _UndoEntry {
  const _StepEntry(this.step);

  final CanvasHistoryStep step;
}

class _RedoStep extends _RedoEntry {
  const _RedoStep(this.step);

  final CanvasHistoryStep step;
}

/// Reconciles the undo stack, the erase tool, and the clear control against
/// [document] and the server's op stream.
class CanvasOpsController {
  CanvasOpsController({
    required this.channelId,
    required this.client,
    required this.document,
    required this.commits,
    required this.onError,
    this.onRemoveFailed,
    this.onObjectPlaced,
    this.onUnknownOutcome,
    this.onWrite,
    this.isLocked = _nothingLocked,
    this.typed,
    Map<String, api.CanvasObject?>? deleted,
  }) : _deleted = deleted ?? {};

  bool _disposed = false;

  /// How the board lays a note's text out, so a note grows to the room its rendered Markdown takes.
  NoteSpanBuilder? noteSpans;

  /// How the board draws a text box's text, which sizes an edited one.
  NoteSpanBuilder? textSpans;

  Offset? _lastErase;

  /// Stops retries and any batch still walking, once the pane is gone.
  void dispose() => _disposed = true;

  /// Mints the op id once so every retry of one request is the same op.
  Future<T> _sendOp<T>(
    Future<T> Function(String opId) send, {
    bool Function()? giveUp,
  }) {
    if (!_disposed) onWrite?.call();
    final opId = newCanvasOpId();
    return retryCanvasRequest(
      () => send(opId),
      giveUp: giveUp ?? () => _disposed,
    );
  }

  final _objectOps = ObjectOpChain();

  /// [_sendOp] after every earlier change to the same object has settled.
  Future<T> _sendObjectOp<T>(
    String objectId,
    Future<T> Function(String opId) send, {
    bool Function()? giveUp,
  }) => _objectOps.run(objectId, () => _sendOp(send, giveUp: giveUp));

  /// Reads the board again when a refused change may still have landed, so the screen follows the server rather than the rollback.
  void _settleUnknownOutcome(api.ApiException error) {
    if (error is api.TransportException) unawaited(readAgain());
  }

  /// The feed, then the region: the change may have been heard of already, and the feed says nothing twice.
  Future<void> readAgain() async {
    await onUnknownOutcome?.call();
    if (!_disposed) await onRemoveFailed?.call();
  }

  /// Called as this viewer sends a change to the board.
  final VoidCallback? onWrite;

  /// Reads the feed again, for when this board may not show what the server holds.
  final Future<void> Function()? onUnknownOutcome;

  static bool _nothingLocked(String objectId) => false;

  /// Whether an object is locked in place; a drag, a resize and an erase all pass through one.
  final bool Function(String objectId) isLocked;

  /// The rule every change on this board is asked against.
  CanvasRights rights({required bool manageCanvas, required String? selfId}) =>
      CanvasRights(
        document: document,
        isLocked: isLocked,
        manageCanvas: manageCanvas,
        selfId: selfId,
      );

  /// Text typed into objects and not saved yet, which goes with an object this person removes.
  final TextOutbox<CanvasTyped>? typed;

  /// What `canvasDeletedIdsProvider` holds.
  final Map<String, api.CanvasObject?> _deleted;

  /// Ids an undo is placing, which the person can delete before the reply.
  final _placing = <String>{};
  bool deletedHere(String id) => _deleted.containsKey(id);

  /// Forgets that [id] was deleted, now that it is typed in again; false while an undo that placed it still takes it back.
  bool cameBack(String id) {
    if (_placing.contains(id)) return false;
    _deleted.remove(id);
    return true;
  }

  final String channelId;
  final api.SlimmApi client;
  final CanvasDocument document;
  final CanvasCommitQueue commits;

  /// A sentence to show once an op this controller submitted fails.
  final void Function(String message) onError;

  /// Reads the region again, so what a refused change hid or rolled back is
  /// shown as the server has it, the way a restore does.
  final Future<void> Function()? onRemoveFailed;

  /// Called for an object this controller placed again, so its bitmap is fetched.
  final void Function(api.CanvasObject object)? onObjectPlaced;

  late final CanvasHistory<_UndoEntry, _RedoEntry> _history = CanvasHistory(
    CanvasHistoryHost(
      undoStep: _undoStep,
      redoStep: _redoStep,
      isSkipped: (redo) => redo is _Skipped,
      isNoRedo: (redo) => redo is _NoRedo,
      isNoUndo: (undo) => undo is _NoUndo,
      isDisposed: () => _disposed,
      onError: (message) => onError(message),
    ),
  );
  final Set<String> _dragBatch = <String>{};
  _DragState? _drag;
  _ResizeState? _resize;
  _GroupDragState? _groupDrag;
  _FrameDrag? _frameDrag;

  /// Frames (decision 0145): drops, a frame's drag, its title and removing only the frame.
  late final CanvasFrameOps frames = CanvasFrameOps(
    CanvasFrameHost(
      channelId: channelId,
      client: client,
      document: document,
      isLocked: isLocked,
      sendChained: _sendChained,
      pushStep: (step) => _pushUndo(_StepEntry(step)),
      onError: onError,
      reportHistoryFailure: (error, message) {
        final gone = error is api.NotFoundException && _history.isBusy;
        _reportHistoryFailure(error, message);
        return gone;
      },
      settleUnknownOutcome: _settleUnknownOutcome,
      rereadRegion: _rereadRegion,
    ),
  );

  bool get canUndo => _history.canUndo;
  bool get canRedo => _history.canRedo;

  /// Records a just-drawn gesture's object ids so [undo] can reverse it as
  /// one unit, matching what one continuous stroke split into.
  void recordDraw(List<String> objectIds) {
    if (objectIds.isEmpty) return;
    _pushUndo(_DrawEntry(objectIds));
  }

  /// An id [CanvasCommitQueue.undoPlacement] armed while in flight has now
  /// landed; wired as the queue's `onEraseOnConfirm` callback.
  Future<void> eraseOnConfirm(String id) async {
    await _submitRemove([id]);
  }

  /// Deletes [objectId] (and the rest of its mark) for good: hidden at once, then
  /// purged on the server, with the rows kept so [undo] can place them again.
  /// An object still in the placement queue is settled there instead, like the
  /// eraser and undo do: the server has not seen it, so a delete would 404 and
  /// the placement would land after. A moderator's delete also takes a locked object.
  Future<void> deleteSelected(
    String objectId, {
    bool manageCanvas = false,
    String? selfId,
  }) async {
    bool pinned(String id) => !manageCanvas && isLocked(id);
    if (pinned(objectId)) return;
    if (document.edges.knows(objectId)) {
      await eraseEdge(objectId);
      return;
    }
    await deleteObjects([objectId], manageCanvas: manageCanvas, selfId: selfId);
  }

  /// Reverses the most recent drawn or erased gesture and makes it available to [redo]; an entry leaves the stack only once its reversal succeeded.
  Future<void> undo() => _afterTyped(_history.undo);

  /// Waits for typed text on its way, which is a newer step than any on the stack; not taken when it came back or was thrown away, null when there is none.
  Future<TextAnswers<CanvasTyped>>? _typedSaved() =>
      typed?.settled((text) => text.channelId == channelId);

  /// The clear the person pressed last, until it is done.
  Future<void>? _clearing;

  /// At once when nothing waits, so what the person takes back leaves the board as they press.
  Future<void> _afterTyped(Future<void> Function() step) async {
    if (_clearing case final clearing?) await clearing;
    final saved = _typedSaved();
    if (saved == null || (await saved).taken) await step();
  }

  Future<_RedoEntry?> _undoStep(_UndoEntry entry) => switch (entry) {
    final _DrawEntry draw => _undoDraw(draw),
    _EraseEntry(:final opIds, :final objectIds) => _restore(opIds, objectIds),
    final _PurgeEntry purge => _undoPurge(purge),
    _MoveEntry(
      :final objectId,
      :final fromX,
      :final fromY,
      :final fromW,
      :final fromH,
    ) =>
      _undoMove(objectId, fromX, fromY, fromW, fromH),
    _MoveGroupEntry(:final from) => _undoMoveGroup(from),
    _ReorderEntry(:final objectId, :final fromZIndex) => _undoReorder(
      objectId,
      fromZIndex,
    ),
    _EditEntry(:final objectId, :final fromText) => _undoEdit(
      objectId,
      fromText,
    ),
    _TextEditEntry(:final objectId, :final from) => _undoTextEdit(
      objectId,
      from,
    ),
    _EdgeEditEntry(:final objectId, :final inverse) => _undoEdgeEdit(
      objectId,
      inverse,
    ),
    _StyleEntry(:final objectId, :final from) => _undoStyle(objectId, from),
    _StepEntry(:final step) => _runStep(step.undo, () => _RedoStep(step)),
    _NoUndo() => Future.value(const _NoRedo()),
  };

  /// Re-applies the most recently undone gesture, or does nothing if there
  /// is none. Any fresh edit since the undo has already dropped it.
  Future<void> redo() => _afterTyped(_history.redo);

  Future<_UndoEntry?> _redoStep(_RedoEntry entry) => switch (entry) {
    final _RedoRestore restore => _redoRestore(restore),
    _RedoRemove(:final objectIds) => _redoRemove(objectIds),
    _RedoPurge(:final objectIds) => _redoPurge(objectIds),
    final _RedoMove move => _redoMove(move),
    _RedoMoveGroup(:final to) => _redoMoveGroup(to),
    _RedoReorder(:final objectId, :final toZIndex) => _redoReorder(
      objectId,
      toZIndex,
    ),
    _RedoEdit(:final objectId, :final toText) => _redoEdit(objectId, toText),
    _RedoTextEdit(:final objectId, :final to) => _redoTextEdit(objectId, to),
    _RedoEdgeEdit(:final objectId, :final change) => _redoEdgeEdit(
      objectId,
      change,
    ),
    _RedoStyle(:final objectId, :final to) => _redoStyle(objectId, to),
    _RedoStep(:final step) => _runStep(step.redo, () => _StepEntry(step)),
    _NoRedo() || _Skipped() => Future.value(const _NoUndo()),
  };

  /// Runs a feature's own history step: its opposite on success, nothing to retry when its objects are gone.
  Future<R?> _runStep<R>(
    Future<StepOutcome> Function() run,
    R Function() opposite,
  ) async => switch (await run()) {
    StepOutcome.done => opposite(),
    StepOutcome.failed => null,
    StepOutcome.gone => _gone(),
  };

  Future<_UndoEntry?> _redoRestore(_RedoRestore entry) async {
    if (!await _restoreOps(entry.opIds, 'That could not be redone.')) {
      return null;
    }
    return _DrawEntry([...entry.objectIds, ..._drawAgain(entry.unsaved)]);
  }

  Future<_UndoEntry?> _redoRemove(List<String> ids) async {
    final removable = [
      for (final id in ids)
        if (!isLocked(id)) id,
    ];
    for (final id in removable) {
      if (document.isAlive(id)) document.removeObject(id);
    }
    document.refresh();
    final removed = await _submitRemove(
      removable,
      errorMessage: 'That could not be redone.',
    );
    if (!removed.ok) return null;
    if (removed.opIds.isEmpty) return const _NoUndo();
    return _EraseEntry(removed.opIds, removable);
  }

  /// Cancels or arms anything of [entry] still in the placement queue,
  /// and removes the rest - already committed, or removed meanwhile, since
  /// only a killed (never-landed) id needs nothing further - with ordinary ops.
  Future<_RedoEntry?> _undoDraw(_DrawEntry entry) async {
    final unsaved = entry.unsaved;
    final immediate = <String>[];
    for (final id in entry.objectIds) {
      if (unsaved.containsKey(id)) continue;
      final copy = canvasObjectCopy(document, id);
      final outcome = commits.undoPlacement(id);
      if (outcome != UndoPlacementOutcome.unresolved && copy != null) {
        unsaved[id] = copy;
      }
      switch (outcome) {
        case UndoPlacementOutcome.cancelled:
          document.kill(id);
        case UndoPlacementOutcome.armed:
          document.removeObject(id);
        case UndoPlacementOutcome.unresolved:
          if (isLocked(id)) continue;
          if (document.isAlive(id)) {
            document.removeObject(id);
            immediate.add(id);
          } else if (document.wasRemoved(id)) {
            // Removed, not killed: the server decides, and answers 0 if it is gone.
            immediate.add(id);
          }
      }
    }
    document.refresh();
    final removed = await _submitRemove(immediate);
    if (!removed.ok) return null;
    final opIds = removed.opIds;
    if (opIds.isEmpty && unsaved.isEmpty) return const _Skipped();
    return _RedoRestore(opIds, opIds.isEmpty ? [] : immediate, unsaved.values);
  }

  /// Ink and shapes are what the eraser takes; an image or a note goes through the object menu's Delete.
  static bool _isInk(CanvasStroke stroke) =>
      stroke.kind == CanvasObjectKind.stroke ||
      stroke.kind == CanvasObjectKind.shape;

  /// Undoes an erase or a clear. The local resurrect is not attempted - the
  /// removed stroke's payload was freed on removal - so a live
  /// `CanvasObjectsRestored` frame or the next catch-up is what brings the
  /// object back.
  Future<_RedoEntry?> _restore(List<String> opIds, List<String> ids) async {
    if (!await _restoreOps(opIds, 'That could not be undone.')) return null;
    return ids.isEmpty ? const _NoRedo() : _RedoRemove(ids);
  }

  /// Restores each op, dropping it from [opIds] once done so a retry of a
  /// half-finished list does not restore the same op twice.
  Future<bool> _restoreOps(List<String> opIds, String errorMessage) async {
    try {
      while (opIds.isNotEmpty) {
        final target = opIds.first;
        await _sendOp(
          (id) => client.submitCanvasOp(
            channelId,
            id: id,
            kind: 'restore',
            targetOp: target,
          ),
        );
        opIds.removeAt(0);
      }
      return true;
    } on api.ApiException {
      onError(errorMessage);
      return false;
    }
  }

  void _pushUndo(_UndoEntry entry) => _history.pushUndo(entry);
}
