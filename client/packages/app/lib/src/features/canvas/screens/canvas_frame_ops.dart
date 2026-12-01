// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What frames add to the changes a gesture commits (decision 0145): a drop that puts an object in or
/// out of a frame, a drag that moves a frame with everything it holds, renaming a frame and removing
/// only the frame, each sent as one `ops/batch` and recorded as one undo step.
library;

import 'dart:ui';

import 'package:slimm_api/api.dart' as api;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../ids.dart';
import '../providers/canvas_object_inputs.dart' show canvasFrameKey;
import 'canvas_history_step.dart';

/// One object's box and frame before and after a gesture.
class FrameChange {
  const FrameChange(
    this.id, {
    required this.from,
    required this.to,
    this.fromFrame,
    this.toFrame,
  });

  final String id;
  final ObjectBox from;
  final ObjectBox to;
  final String? fromFrame;
  final String? toFrame;

  bool get moves => from != to;
  bool get reframes => fromFrame != toFrame;
  bool get isChange => moves || reframes;

  FrameChange get reversed => FrameChange(
    id,
    from: to,
    to: from,
    fromFrame: toFrame,
    toFrame: fromFrame,
  );
}

/// What the frame operations need from the controller that owns the board's requests and history.
class CanvasFrameHost {
  const CanvasFrameHost({
    required this.channelId,
    required this.client,
    required this.document,
    required this.isLocked,
    required this.sendChained,
    required this.pushStep,
    required this.onError,
    required this.reportHistoryFailure,
    required this.settleUnknownOutcome,
    required this.rereadRegion,
  });

  final String channelId;
  final api.SlimmApi client;
  final CanvasDocument document;
  final bool Function(String id) isLocked;

  /// Sends one request after every earlier change to [ids] has settled, retrying a transient failure with the same request.
  final Future<T> Function<T>(Iterable<String> ids, Future<T> Function() send)
  sendChained;
  final void Function(CanvasHistoryStep step) pushStep;
  final void Function(String message) onError;

  /// Reports a failed undo or redo; true when it only found its objects deleted elsewhere.
  final bool Function(api.ApiException error, String message)
  reportHistoryFailure;
  final void Function(api.ApiException error) settleUnknownOutcome;

  /// Reads the region of [ids] again, after a removal that may not have landed freed their local copies.
  final void Function(List<String> ids) rereadRegion;
}

/// The most ops one `ops/batch` carries.
const int maxBatchOps = 200;

class CanvasFrameOps {
  CanvasFrameOps(this._host);

  final CanvasFrameHost _host;
  CanvasDocument get _document => _host.document;

  CanvasFrames? _drag;
  Set<String> _dragged = const {};

  /// Starts watching a drag of [ids], so a pointer move can outline the frame it would land in.
  void beginDrag(Iterable<String> ids) {
    _dragged = ids.toSet();
    _drag = _document.liveFrameIds.isEmpty ? null : CanvasFrames(_document);
  }

  /// Outlines the frame the roots of the drag would land in at their boxes now; null when none.
  void moveDrag() {
    final frames = _drag;
    if (frames == null) return;
    _document.dropTargetFrameId.value = _targets(
      frames,
      _dragged,
    ).values.nonNulls.firstOrNull;
  }

  void endDrag() {
    _drag = null;
    _dragged = const {};
    _document.dropTargetFrameId.value = null;
  }

  /// The frame each dragged root would land in now. A root is a dragged object whose own frame is not dragged with it.
  Map<String, String?> _targets(CanvasFrames frames, Set<String> dragged) {
    final held = frames.withDescendants([
      for (final id in dragged)
        if (_document.kindOf(id) == CanvasObjectKind.frame) id,
    ]);
    return {
      for (final id in dragged)
        if (!dragged.contains(_document.frameOf(id)))
          if (_document.objectBounds(id) case final b?)
            id: frames.dropTarget(
              id,
              Rect.fromLTWH(b.x, b.y, b.w, b.h),
              exclude: {...dragged, ...held},
            ),
    };
  }

  /// The changes a finished drag of [from] amounts to: each box that moved and each root now in another frame.
  List<FrameChange> changesFor(Map<String, ObjectBox> from) {
    final targets = _targets(CanvasFrames(_document), from.keys.toSet());
    return [
      for (final MapEntry(:key, :value) in from.entries)
        if (_document.objectBounds(key) case final to?)
          FrameChange(
            key,
            from: value,
            to: to,
            fromFrame: _document.frameOf(key),
            toFrame: targets.containsKey(key)
                ? targets[key]
                : _document.frameOf(key),
          ),
    ].where((change) => change.isChange).toList();
  }

  /// Sends [changes] as one batch and records them as one undo step. The boxes are already showing from the drag;
  /// a refusal puts everything back. Returns whether it landed.
  Future<bool> commit(
    List<FrameChange> changes, {
    String failure = 'That could not be moved.',
  }) async {
    if (changes.isEmpty) return true;
    if (_opCount(changes) > maxBatchOps) {
      _revert(changes);
      _host.onError('That is too much to move at once.');
      return false;
    }
    final outcome = await _send(changes, (error) {
      _host.onError(failure);
      return false;
    });
    if (outcome != StepOutcome.done) return false;
    _host.pushStep(_stepFor(changes));
    return true;
  }

  int _opCount(List<FrameChange> changes) =>
      changes.where((c) => c.moves).length +
      changes.where((c) => c.reframes).length;

  void _revert(List<FrameChange> changes) {
    _applyLocally([for (final c in changes) c.reversed], onlyIfShowing: true);
  }

  /// Shows [changes] on the board; with [onlyIfShowing] only where the board still shows their start, so a remote change that landed meanwhile stays.
  void _applyLocally(List<FrameChange> changes, {bool onlyIfShowing = false}) {
    for (final c in changes) {
      if (c.moves &&
          (!onlyIfShowing || _document.objectBounds(c.id) == c.from)) {
        _document.moveObject(c.id, c.to.x, c.to.y, c.to.w, c.to.h);
      }
      if (c.reframes &&
          (!onlyIfShowing || _document.frameOf(c.id) == c.fromFrame)) {
        _document.setFrameOf(c.id, c.toFrame);
      }
    }
    _document.refresh();
  }

  List<api.CanvasOpInput> _opsFor(List<FrameChange> changes) => [
    for (final c in changes)
      if (c.moves)
        api.CanvasOpInput(
          id: newCanvasOpId(),
          kind: 'move',
          objectId: c.id,
          x: c.to.x,
          y: c.to.y,
          w: c.to.w,
          h: c.to.h,
        ),
    for (final c in changes)
      if (c.reframes)
        api.CanvasOpInput(
          id: newCanvasOpId(),
          kind: 'edit',
          objectId: c.id,
          props: {canvasFrameKey: c.toFrame},
        ),
  ];

  /// Shows [changes] and sends them; [fail] says what a refusal reports and whether it was only a missing object.
  Future<StepOutcome> _send(
    List<FrameChange> changes,
    bool Function(api.ApiException error) fail,
  ) async {
    _applyLocally(changes);
    final ops = _opsFor(changes);
    try {
      await _host.sendChained(
        [for (final c in changes) c.id]..sort(),
        () => _host.client.submitCanvasOpBatch(_host.channelId, ops),
      );
      return StepOutcome.done;
    } on api.ApiException catch (error) {
      _revert(changes);
      _host.settleUnknownOutcome(error);
      return fail(error) ? StepOutcome.gone : StepOutcome.failed;
    }
  }

  CanvasHistoryStep _stepFor(List<FrameChange> changes) {
    Future<StepOutcome> run(List<FrameChange> next, String verb) => _send(
      next,
      (error) => _host.reportHistoryFailure(error, 'That could not be $verb.'),
    );
    return CanvasHistoryStep(
      undo: () => run([for (final c in changes) c.reversed], 'undone'),
      redo: () => run(changes, 'redone'),
    );
  }

  /// Retitles [id], which sends one `edit` and records it as one undo step.
  Future<bool> rename(String id, String title) async {
    final held = _document.frameTitleOf(id);
    final style = _document.frameStyleOf(id);
    if (held == null || style == null || held == title || _host.isLocked(id)) {
      return false;
    }
    Future<StepOutcome> write(String next, String verb) async {
      final before = _document.frameTitleOf(id);
      if (before == null) return StepOutcome.gone;
      _document
        ..setFrameLook(id, title: next, style: style)
        ..refresh();
      try {
        await _host.sendChained(
          [id],
          () => _host.client.submitCanvasOpBatch(_host.channelId, [
            api.CanvasOpInput(
              id: newCanvasOpId(),
              kind: 'edit',
              objectId: id,
              props: {'title': next.isEmpty ? null : next},
            ),
          ]),
        );
        return StepOutcome.done;
      } on api.ApiException catch (error) {
        if (_document.frameTitleOf(id) == next) {
          _document
            ..setFrameLook(id, title: before, style: style)
            ..refresh();
        }
        _host.settleUnknownOutcome(error);
        final gone = _host.reportHistoryFailure(
          error,
          'That could not be $verb.',
        );
        return gone ? StepOutcome.gone : StepOutcome.failed;
      }
    }

    final outcome = await write(title, 'renamed');
    if (outcome != StepOutcome.done) return false;
    _host.pushStep(
      CanvasHistoryStep(
        undo: () => write(held, 'undone'),
        redo: () => write(title, 'redone'),
      ),
    );
    return true;
  }

  /// Deletes only the frame [id]: what it held stays where it lies and moves up into the frame around it.
  /// Sent as one batch (each direct member's `edit`, then the `remove`), and undone by restoring the frame and putting the members back.
  Future<bool> removeFrame(String id) async {
    final members = _document.frameMembers()[id] ?? const <String>[];
    final parent = _document.frameOf(id);
    if (_host.isLocked(id) || members.any(_host.isLocked)) {
      _host.onError('Unlock the frame and what is in it first.');
      return false;
    }
    final boxOf = {
      for (final m in members)
        if (_document.objectBounds(m) case final b?) m: b,
    };
    final changes = [
      for (final m in members)
        if (boxOf[m] case final box?)
          FrameChange(m, from: box, to: box, fromFrame: id, toFrame: parent),
    ];
    String? removedOp;
    Future<StepOutcome> remove(bool Function(api.ApiException) fail) async {
      final removeId = newCanvasOpId();
      final ops = [
        ..._opsFor(changes),
        api.CanvasOpInput(id: removeId, kind: 'remove', objectIds: [id]),
      ];
      for (final c in changes) {
        _document.setFrameOf(c.id, c.toFrame);
      }
      _document
        ..removeObject(id)
        ..refresh();
      try {
        await _host.sendChained(
          [id, ...changes.map((c) => c.id)]..sort(),
          () => _host.client.submitCanvasOpBatch(_host.channelId, ops),
        );
        removedOp = removeId;
        return StepOutcome.done;
      } on api.ApiException catch (error) {
        for (final c in changes) {
          _document.setFrameOf(c.id, c.fromFrame);
        }
        _host.rereadRegion([id]);
        _document.refresh();
        _host.settleUnknownOutcome(error);
        return fail(error) ? StepOutcome.gone : StepOutcome.failed;
      }
    }

    final first = await remove((error) {
      _host.onError('That frame could not be removed.');
      return false;
    });
    if (first != StepOutcome.done) return false;
    _host.pushStep(
      CanvasHistoryStep(
        undo: () async {
          try {
            await _host.sendChained(
              [id],
              () => _host.client.submitCanvasOp(
                _host.channelId,
                id: newCanvasOpId(),
                kind: 'restore',
                targetOp: removedOp,
              ),
            );
          } on api.ApiException catch (error) {
            return _host.reportHistoryFailure(
                  error,
                  'That could not be undone.',
                )
                ? StepOutcome.gone
                : StepOutcome.failed;
          }
          return _send(
            [for (final c in changes) c.reversed],
            (error) =>
                _host.reportHistoryFailure(error, 'That could not be undone.'),
          );
        },
        redo: () => remove(
          (error) =>
              _host.reportHistoryFailure(error, 'That could not be redone.'),
        ),
      ),
    );
    return true;
  }
}
