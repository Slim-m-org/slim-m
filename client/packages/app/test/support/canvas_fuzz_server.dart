// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An in-memory model of the server's canvas for the engine fuzz, written from `crates/slimm-server/src/store/canvas/` and `.../http/canvas/`: same dense seq, op rows only for real state transitions, soft delete and restore fence, locked-object skip.
/// It answers in wire JSON and publishes the server's frames, so the real `CanvasEngine` runs end to end.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:slimm_api/api.dart' as api;

import 'canvas_fuzz_model.dart';

export 'canvas_fuzz_model.dart';

class FuzzServer {
  FuzzServer({required this.channelId, required this.publish});

  final String channelId;
  final void Function(api.ServerEvent event) publish;

  final Map<String, FuzzObject> objects = {};
  final List<FuzzOp> ops = [];
  final Map<String, FuzzOp> opById = {};
  final Set<String> locked = {};
  final Set<String> moderators = {};
  int _clock = 0;
  int _head = 0;

  /// Deleting an object for good drops the ops that named it, and the feed starts over for whoever has not read past them.
  /// Off where a test replays the feed from its start.
  bool forgetsPurged = false;
  int _swept = 0;

  int get head => _head;

  Iterable<FuzzObject> get liveObjects => objects.values.where((o) => o.live);

  FuzzOp _record(String id, String kind, String actor) {
    final op = FuzzOp(
      seq: ++_head,
      id: id,
      kind: kind,
      actor: actor,
      createdAt: ++_clock,
    );
    ops.add(op);
    opById[id] = op;
    return op;
  }

  // --- place ---

  ({FuzzObject object, bool fresh}) place(
    String actor,
    String id,
    String kind,
    double x,
    double y,
    double w,
    double h,
    Map<String, dynamic> props,
  ) {
    final existing = objects[id];
    if (existing != null) {
      if (!existing.live) {
        throw const FuzzRefusal(409, 'that object was removed');
      }
      return (object: existing, fresh: false);
    }
    final op = _record('place-${head + 1}', 'place', actor)..targets = [id];
    final object = FuzzObject(
      id: id,
      kind: kind,
      x: x,
      y: y,
      w: w,
      h: h,
      z: op.seq,
      seq: op.seq,
      author: actor,
      props: props,
    );
    op.objectId = id;
    objects[id] = object;
    publish(
      api.CanvasObjectPlaced(
        channelId: channelId,
        object: api.CanvasObject.fromJson(object.toJson()),
      ),
    );
    return (object: object, fresh: true);
  }

  // --- ops ---

  FuzzSubmit submit(String actor, Map<String, dynamic> body) {
    final opId = body['id'] as String;
    final replay = opById[opId];
    if (replay != null) {
      final replayed = FuzzSubmit(replay, _affectedOf(replay), false)
        ..seq = replay.seq
        ..kind = replay.kind
        ..id = replay.id
        ..createdAt = replay.createdAt;
      return replayed;
    }
    final may = moderators.contains(actor);
    final kind = body['kind'] as String;
    final result = switch (kind) {
      'remove' => _remove(actor, may, opId, body),
      'clear' || 'clear_scoped' => _clear(actor, may, opId, body),
      'restore' => _restore(actor, may, opId, body),
      'move' => _move(actor, may, opId, body),
      'reorder' => _reorder(actor, may, opId, body),
      'edit' => _edit(actor, may, opId, body),
      _ => throw const FuzzRefusal(400, 'unknown canvas op kind'),
    };
    return result;
  }

  int _affectedOf(FuzzOp op) {
    if (op.kind == 'clear') {
      return objects.values.where((o) => o.deletedAt == op.createdAt).length;
    }
    if (op.kind == 'remove' || op.kind == 'restore') return op.targets.length;
    return 1;
  }

  FuzzSubmit _zero(String opId, String kind) => FuzzSubmit(null, 0, true)
    ..seq = head
    ..kind = kind
    ..id = opId
    ..createdAt = ++_clock;

  FuzzSubmit _done(FuzzOp op, int affected) => FuzzSubmit(op, affected, true)
    ..seq = op.seq
    ..kind = op.kind == 'clear' && (op.kinds.isNotEmpty || op.spared.isNotEmpty)
        ? 'clear_scoped'
        : op.kind
    ..id = op.id
    ..createdAt = op.createdAt;

  FuzzSubmit _remove(
    String actor,
    bool may,
    String opId,
    Map<String, dynamic> body,
  ) {
    final ids = (body['object_ids'] as List).cast<String>();
    if (ids.isEmpty || ids.length > 64) {
      throw const FuzzRefusal(400, 'object_ids must hold between 1 and 64 ids');
    }
    final toRemove = <String>[];
    for (final id in ids) {
      final found = objects[id];
      if (found == null) {
        throw const FuzzRefusal(404, 'that id is not in this channel');
      }
      if (!may && found.author != actor) {
        throw const FuzzRefusal(403, 'forbidden');
      }
      if (found.live) toRemove.add(id);
    }
    toRemove.removeWhere(locked.contains);
    if (toRemove.isEmpty) return _zero(opId, 'remove');
    final op = _record(opId, 'remove', actor);
    for (final id in toRemove) {
      objects[id]!.deletedAt = op.createdAt;
    }
    op.targets = toRemove;
    publish(
      api.CanvasObjectsRemoved(
        channelId: channelId,
        seq: op.seq,
        opId: opId,
        objectIds: toRemove,
      ),
    );
    return _done(op, toRemove.length);
  }

  FuzzSubmit _clear(
    String actor,
    bool may,
    String opId,
    Map<String, dynamic> body,
  ) {
    if (!may) throw const FuzzRefusal(403, 'forbidden');
    final before = body['before_seq'] as int;
    final kinds = ((body['kinds'] as List?) ?? const []).cast<String>();
    final scopeAuthor = body['author_id'] as String?;
    final now = ++_clock;
    final matching = [
      for (final o in objects.values)
        if (o.live &&
            o.seq <= before &&
            (kinds.isEmpty || kinds.contains(o.kind)) &&
            (scopeAuthor == null || o.author == scopeAuthor))
          o,
    ];
    // Unlocked objects first; a clear that finds only locked ones takes them too.
    final unlocked = matching.where((o) => !locked.contains(o.id)).toList();
    final touched = unlocked.isEmpty ? matching : unlocked;
    final spared = [
      for (final o in matching)
        if (!touched.contains(o)) o.id,
    ];
    if (touched.isEmpty) return _zero(opId, 'clear');
    final op =
        FuzzOp(
            seq: ++_head,
            id: opId,
            kind: 'clear',
            actor: actor,
            createdAt: now,
          )
          ..beforeSeq = before
          ..kinds = kinds
          ..scopeAuthor = scopeAuthor
          ..spared = spared;
    ops.add(op);
    opById[opId] = op;
    for (final o in touched) {
      o.deletedAt = now;
    }
    publish(
      api.CanvasCleared(
        channelId: channelId,
        seq: op.seq,
        opId: opId,
        beforeSeq: before,
        scope: api.CanvasClearScope(kinds: kinds, authorId: scopeAuthor),
        sparedIds: spared,
        sparedCount: spared.length,
      ),
    );
    return _done(op, touched.length);
  }

  FuzzSubmit _restore(
    String actor,
    bool may,
    String opId,
    Map<String, dynamic> body,
  ) {
    final target = opById[body['target_op'] as String];
    if (target == null || (target.kind != 'remove' && target.kind != 'clear')) {
      throw const FuzzRefusal(404, 'that id is not in this channel');
    }
    if (!may && (target.kind == 'clear' || target.actor != actor)) {
      throw const FuzzRefusal(403, 'forbidden');
    }
    final dead = <String>[];
    if (target.kind == 'clear') {
      for (final o in objects.values) {
        if (o.seq <= target.beforeSeq! && o.deletedAt == target.createdAt) {
          dead.add(o.id);
        }
      }
    } else {
      for (final id in target.targets) {
        final o = objects[id];
        if (!may && o?.author != actor) {
          throw const FuzzRefusal(403, 'forbidden');
        }
        if (o != null && o.deletedAt == target.createdAt) dead.add(id);
      }
    }
    if (dead.isEmpty) return _zero(opId, 'restore');
    final op = _record(opId, 'restore', actor)
      ..targetOp = target.id
      ..targets = dead;
    for (final id in dead) {
      objects[id]!.deletedAt = null;
    }
    publish(
      api.CanvasObjectsRestored(
        channelId: channelId,
        seq: op.seq,
        opId: opId,
        objectIds: dead.length > 64 ? const [] : dead,
      ),
    );
    return _done(op, dead.length);
  }

  FuzzObject _target(String actor, bool may, Map<String, dynamic> body) {
    final id = body['object_id'] as String;
    final found = objects[id];
    if (found == null) {
      throw const FuzzRefusal(404, 'that id is not in this channel');
    }
    if (!may && found.author != actor) {
      throw const FuzzRefusal(403, 'forbidden');
    }
    if (locked.contains(id)) {
      throw const FuzzRefusal(409, 'that object is locked in place');
    }
    return found;
  }

  FuzzSubmit _move(
    String actor,
    bool may,
    String opId,
    Map<String, dynamic> body,
  ) {
    final found = _target(actor, may, body);
    final x = (body['x'] as num).toDouble();
    final y = (body['y'] as num).toDouble();
    final w = (body['w'] as num).toDouble();
    final h = (body['h'] as num).toDouble();
    if (!found.live) return _zero(opId, 'move');
    if (w < 0 || h < 0 || w > 8192 || h > 8192) {
      throw const FuzzRefusal(
        400,
        'the object is outside the world or too large',
      );
    }
    found
      ..x = x
      ..y = y
      ..w = w
      ..h = h;
    final op = _record(opId, 'move', actor)
      ..objectId = found.id
      ..targets = [found.id]
      ..x = x
      ..y = y
      ..w = w
      ..h = h;
    publish(
      api.CanvasObjectMoved(
        channelId: channelId,
        seq: op.seq,
        opId: opId,
        objectId: found.id,
        x: x,
        y: y,
        w: w,
        h: h,
      ),
    );
    return _done(op, 1);
  }

  FuzzSubmit _reorder(
    String actor,
    bool may,
    String opId,
    Map<String, dynamic> body,
  ) {
    final found = _target(actor, may, body);
    final z = body['z_index'] as int;
    if (!found.live) return _zero(opId, 'reorder');
    found.z = z;
    final op = _record(opId, 'reorder', actor)
      ..objectId = found.id
      ..targets = [found.id]
      ..z = z;
    publish(
      api.CanvasObjectReordered(
        channelId: channelId,
        seq: op.seq,
        opId: opId,
        objectId: found.id,
        zIndex: z,
      ),
    );
    return _done(op, 1);
  }

  FuzzSubmit _edit(
    String actor,
    bool may,
    String opId,
    Map<String, dynamic> body,
  ) {
    final found = _target(actor, may, body);
    final edit = Map<String, dynamic>.from(body['props'] as Map);
    final frame = found.props['frame_id'];
    final props = switch (found.kind) {
      'note' => {...found.props, ...edit}..removeWhere((_, v) => v == null),
      'text' => {'frame_id': ?frame, ...edit},
      _ => throw const FuzzRefusal(400, 'only typed text can be edited'),
    };
    if (!found.live || mapEquals(props, found.props)) {
      return _zero(opId, 'edit');
    }
    found.props = props;
    final op = _record(opId, 'edit', actor)
      ..objectId = found.id
      ..targets = [found.id]
      ..props = props;
    publish(
      api.CanvasObjectEdited(
        channelId: channelId,
        seq: op.seq,
        opId: opId,
        objectId: found.id,
        props: props,
      ),
    );
    return _done(op, 1);
  }

  // --- delete for good ---

  /// `DELETE .../canvas/objects/{id}`: erases a live object, then drops its row for good and answers it.
  FuzzObject purge(String actor, bool may, String id) {
    final found = objects[id];
    if (found == null) {
      throw const FuzzRefusal(404, 'that id is not in this channel');
    }
    if (!may && found.author != actor) {
      throw const FuzzRefusal(403, 'forbidden');
    }
    if (found.live) {
      if (may) {
        setLocked(id, false);
      } else if (locked.contains(id)) {
        throw const FuzzRefusal(409, 'unlock that object before deleting it');
      }
      _remove(actor, may, 'purge-${head + 1}', {
        'object_ids': [id],
      });
    }
    if (forgetsPurged) _forget(id);
    return objects.remove(id)!;
  }

  /// Drops [id] from the ops that named it, and the ones left naming nothing.
  void _forget(String id) {
    bool named(FuzzOp op) => op.kind != 'clear' && op.targets.contains(id);
    final gone = <FuzzOp>{};
    for (final op in ops.where(named)) {
      op.targets = [...op.targets]..remove(id);
      if (op.targets.isEmpty) gone.add(op);
    }
    // One a restore still names stays, as its target.
    gone.removeWhere(
      (op) => ops.any((o) => o.targetOp == op.id && !gone.contains(o)),
    );
    for (final op in gone) {
      ops.remove(op);
      opById.remove(op.id);
      _swept = math.max(_swept, op.seq);
    }
  }

  // --- locks ---

  void setLocked(String objectId, bool value) {
    final changed = value ? locked.add(objectId) : locked.remove(objectId);
    if (!changed) return;
    publish(
      api.CanvasObjectLockChanged(
        channelId: channelId,
        objectId: objectId,
        locked: value,
      ),
    );
  }

  // --- reads ---

  Map<String, dynamic> viewport(Map<String, String> query) =>
      fuzzViewport(liveObjects, query, head);

  /// How far behind a cursor may be before the feed answers `reset`.
  int resetGap = 2000;

  Map<String, dynamic> feed(int afterSeq, int limit) {
    final reset =
        afterSeq > head ||
        head - afterSeq > resetGap ||
        (afterSeq > 0 && afterSeq < _swept);
    if (reset) {
      return {
        'ops': <Object>[],
        'latest_seq': head,
        'has_more': false,
        'reset': true,
      };
    }
    final page = ops.where((o) => o.seq > afterSeq).take(limit + 1).toList();
    final hasMore = page.length > limit;
    final shown = hasMore ? page.sublist(0, limit) : page;
    return {
      'ops': [for (final op in shown) op.toJson(objects[op.objectId])],
      'latest_seq': head,
      'has_more': hasMore,
      'reset': false,
    };
  }
}
