// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas's text activity log: docs/ROADMAP.md's Phase 6 accessibility
/// fallback, closing the one surface in this product a `CustomPainter`
/// leaves with nothing for a screen reader.
///
/// Plain Dart, like `CanvasSync` and `CanvasOpsController`: recording an op
/// or a live event costs no Riverpod read, only the widget layer that later
/// resolves an actor id into a display name does. What an entry carries is
/// exactly what the wire already decided to disclose - never more.
///
/// **The withheld actor is trusted, not re-derived.** `GET /canvas/ops`
/// already nulls `actor_id` for a moderation act (remove, clear, restore,
/// move) unless the caller holds `MANAGE_CANVAS`, and a live socket frame
/// for those same kinds never carries an actor field at all - see
/// `Event::CanvasObjectsRemoved`'s own doc. This log never guesses a name
/// for a null actor and never treats "no actor on the wire" as "unknown
/// actor, ask again": both read the same way here, as nothing to say.
///
/// **Blocking matches the cursor precedent, not a new rule.**
/// `CanvasCursorRelay.applyRemote` drops a blocked author's pointer before it
/// ever reaches [CanvasCursors]; [CanvasActivityLog] drops a blocked
/// author's entry the same way, before it ever reaches the list a screen
/// reader can browse.
library;

import 'dart:async';
import 'dart:collection';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:slimm_api/api.dart' as api;

/// What happened to the canvas. `resynced` is not a wire kind at all - it
/// marks the one honest gap this log can report: a hard reset skips
/// whatever happened between the old cursor and the fresh snapshot's head,
/// and saying nothing would read as nothing having happened rather than as
/// a known hole.
enum CanvasActivityKind {
  placed,
  moved,
  reordered,
  edited,
  removed,
  cleared,
  restored,
  resynced,
}

/// One line of canvas history, already filtered for blocking and already
/// carrying whatever attribution the wire disclosed - a widget only ever
/// resolves [actorId] into a name, never decides whether to show one.
@immutable
class CanvasActivityEntry {
  const CanvasActivityEntry({
    required this.id,
    required this.kind,
    required this.actorId,
    this.objectKind,
    this.detail,
    this.count = 1,
    this.clearScope,
    required this.at,
  });

  /// The op or object id this entry reports on, for a widget key - not
  /// asserted unique across entries, since a resync carries no op of its own.
  final String id;
  final CanvasActivityKind kind;

  /// Null when the server withheld it (a moderation act, read by a viewer
  /// without `MANAGE_CANVAS`) or a live frame that structurally never
  /// carries one, or the author's account has since been anonymized. All
  /// three read the same way to this log: nothing to attribute.
  final String? actorId;

  /// The wire kind, known for a placement and for an edit of a live object;
  /// the wire's `move` op names no kind, and a removal or a clear may
  /// cover a mix.
  final String? objectKind;

  /// A note's own text, truncated - the one kind whose content is worth
  /// naming here rather than just its kind. Null for every other
  /// [CanvasActivityKind.placed] entry, and always null for every other
  /// kind: a stroke's ink, an image's bytes and a shape's outline have
  /// nothing a sentence could usefully say about them.
  final String? detail;

  /// How many objects this entry covers. A real count for `removed` and
  /// `restored`; always 1 for `placed` and `moved`; ignored by the sentence
  /// builder for `cleared` and `resynced`, which carry none on the wire.
  final int count;

  /// What a [CanvasActivityKind.cleared] entry cleared; null or everything reads as the whole canvas.
  final api.CanvasClearScope? clearScope;
  final DateTime at;
}

/// Records canvas activity for the accessibility panel and a throttled live
/// announcement, bounded so an old, busy channel cannot grow this without
/// limit for as long as one pane stays open.
class CanvasActivityLog extends ChangeNotifier {
  CanvasActivityLog({
    required this.isBlocked,
    this.kindOf,
    this.capacity = 200,
    this.announceDelay = const Duration(seconds: 2),
  });

  /// The same predicate `CanvasCursorRelay.isBlocked` already takes - this
  /// log invents no second way to ask.
  final bool Function(String userId) isBlocked;
  final int capacity;

  /// The wire kind of a live object, for an edit, which names only its id.
  final String? Function(String objectId)? kindOf;

  /// A burst of quick changes (a multi-segment stroke, an erase drag over
  /// several strokes) flushes as one announcement rather than one per
  /// change, which would read as noise rather than news.
  final Duration announceDelay;

  final Queue<CanvasActivityEntry> _entries = Queue<CanvasActivityEntry>();
  List<CanvasActivityEntry> get entries => _entries.toList(growable: false);

  final List<CanvasActivityEntry> _pending = [];
  Timer? _timer;

  /// Bumped every time a throttled batch is ready to announce. A widget
  /// listens for this changing, not for a specific value: two batches that
  /// happen to summarize identically must still both fire, which a
  /// `ValueNotifier`'s equality-gated `==` check would silently swallow.
  int announcementTick = 0;

  /// Records one op read off `GET /canvas/ops`, during catch-up. `actorId`
  /// on the op is already the server's own disclosure decision.
  void recordOp(api.CanvasOp op) {
    switch (op) {
      case api.CanvasPlaceOp(:final object):
        if (object != null) _recordPlace(op.id, object);
      case api.CanvasRemoveOp(:final actorId, :final objectIds):
        _add(
          _entry(op.id, CanvasActivityKind.removed, actorId, objectIds.length),
        );
      case api.CanvasClearOp(:final actorId, :final scope):
        _add(
          _entry(op.id, CanvasActivityKind.cleared, actorId, 1, scope: scope),
        );
      case api.CanvasRestoreOp(:final actorId, :final objectIds):
        _add(
          _entry(op.id, CanvasActivityKind.restored, actorId, objectIds.length),
        );
      case api.CanvasMoveOp(:final actorId):
        _add(_entry(op.id, CanvasActivityKind.moved, actorId, 1));
      case api.CanvasReorderOp(:final actorId):
        _add(_entry(op.id, CanvasActivityKind.reordered, actorId, 1));
      case api.CanvasEditOp(:final actorId, :final objectId):
        _recordEdit(op.id, actorId, objectId);
      case api.CanvasUnknownOp():
        break;
    }
  }

  /// A live placement: the one live event that ever carries a real actor,
  /// since placing is not a moderation act - see `CanvasObjectPlaced`'s own
  /// wire shape.
  void recordPlacedLive(api.CanvasObject object) =>
      _recordPlace(object.id, object);

  /// A live `CanvasObjectsRemoved` frame: no actor field to read at all,
  /// unlike the durable feed row the same removal also produced.
  void recordRemovedLive(String opId, List<String> objectIds) =>
      _add(_entry(opId, CanvasActivityKind.removed, null, objectIds.length));

  void recordClearedLive(
    String opId, {
    api.CanvasClearScope scope = api.CanvasClearScope.everything,
  }) => _add(_entry(opId, CanvasActivityKind.cleared, null, 1, scope: scope));

  void recordRestoredLive(String opId, int count) =>
      _add(_entry(opId, CanvasActivityKind.restored, null, count));

  void recordMovedLive(String opId) =>
      _add(_entry(opId, CanvasActivityKind.moved, null, 1));

  /// A live `CanvasObjectReordered` frame: restacking another member's
  /// object needs `MANAGE_CANVAS`, the same moderation-capable shape a move
  /// carries, so this live frame has no actor field either - see
  /// `CanvasObjectReordered`'s own wire doc.
  void recordReorderedLive(String opId) =>
      _add(_entry(opId, CanvasActivityKind.reordered, null, 1));

  /// A live `CanvasObjectEdited` frame: editing another member's note needs
  /// `MANAGE_CANVAS`, so like a move it names no actor.
  void recordEditedLive(String opId, String objectId) =>
      _recordEdit(opId, null, objectId);

  void _recordEdit(String opId, String? actorId, String objectId) => _add(
    CanvasActivityEntry(
      id: opId,
      kind: CanvasActivityKind.edited,
      actorId: actorId,
      objectKind: kindOf?.call(objectId),
      at: _now(),
    ),
  );

  /// A hard reset happened: whatever changed between the old cursor and the
  /// fresh snapshot's head is unrecoverable, and this is the one line that
  /// says so rather than leaving a silent gap in the history.
  void recordResync() => _add(
    CanvasActivityEntry(
      id: 'resync-${_now().microsecondsSinceEpoch}',
      kind: CanvasActivityKind.resynced,
      actorId: null,
      at: _now(),
    ),
  );

  void _recordPlace(String id, api.CanvasObject object) => _add(
    CanvasActivityEntry(
      id: id,
      kind: CanvasActivityKind.placed,
      actorId: object.authorId,
      objectKind: object.kind,
      detail: _noteDetail(object),
      at: _now(),
    ),
  );

  /// A note's own text, truncated to a length worth reading aloud in a
  /// throttled announcement rather than reciting a note in full. Null for
  /// every other kind, and for a note whose `props.text` this client cannot
  /// read - the same "unparseable" case `canvasStrokeInputFrom` already
  /// treats as nothing rather than guessing.
  static String? _noteDetail(api.CanvasObject object) {
    if (object.kind != 'note' && object.kind != 'text') return null;
    final text = object.props['text'];
    if (text is! String) return null;
    final line = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (line.isEmpty) return null;
    const limit = 80;
    // Cut by grapheme so an emoji or accent straddling the limit is never split.
    final graphemes = line.characters;
    return graphemes.length > limit ? '${graphemes.take(limit)}…' : line;
  }

  CanvasActivityEntry _entry(
    String id,
    CanvasActivityKind kind,
    String? actorId,
    int count, {
    api.CanvasClearScope? scope,
  }) => CanvasActivityEntry(
    id: id,
    kind: kind,
    actorId: actorId,
    count: count,
    clearScope: scope,
    at: _now(),
  );

  DateTime _now() => clock.now();

  void _add(CanvasActivityEntry entry) {
    final actor = entry.actorId;
    if (actor != null && isBlocked(actor)) return;
    _entries.addLast(entry);
    while (_entries.length > capacity) {
      _entries.removeFirst();
    }
    _pending.add(entry);
    _timer ??= Timer(announceDelay, _flush);
    notifyListeners();
  }

  void _flush() {
    _timer = null;
    if (_pending.isEmpty) return;
    announcementTick++;
    notifyListeners();
  }

  /// The entries the just-bumped [announcementTick] covers, clearing the
  /// pending batch. Idempotent-shaped: calling this without a new flush in
  /// between answers empty rather than replaying the same batch twice.
  List<CanvasActivityEntry> takeAnnouncementBatch() {
    final batch = List<CanvasActivityEntry>.unmodifiable(_pending);
    _pending.clear();
    return batch;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }
}

/// One sentence summarizing a batch flushed together, so a burst of quick
/// changes announces once rather than once per change. [nameFor] resolves
/// an actor id into a display name; null (or a null return) renders as no
/// attribution at all, never as "someone" for a withheld moderation act.
String summarizeCanvasActivity(
  List<CanvasActivityEntry> batch, {
  String? Function(String userId)? nameFor,
}) {
  if (batch.isEmpty) return '';
  if (batch.length == 1) {
    return describeCanvasActivityEntry(batch.single, nameFor: nameFor);
  }

  final totals = <CanvasActivityKind, int>{};
  for (final entry in batch) {
    totals[entry.kind] = (totals[entry.kind] ?? 0) + entry.count;
  }
  final parts = totals.entries
      .map((e) => '${e.value} ${_kindLabel(e.key)}')
      .join(', ');
  return 'Canvas activity: $parts.';
}

/// One sentence for a single entry - what [summarizeCanvasActivity] falls
/// back to for a batch of one, and what a full activity list renders per
/// row, so the two surfaces cannot describe the same entry two ways.
String describeCanvasActivityEntry(
  CanvasActivityEntry entry, {
  String? Function(String userId)? nameFor,
}) {
  final who = entry.actorId == null ? null : nameFor?.call(entry.actorId!);
  return switch (entry.kind) {
    CanvasActivityKind.placed => _describePlaced(entry, who),
    CanvasActivityKind.moved =>
      who == null ? 'An object was moved.' : '$who moved an object.',
    CanvasActivityKind.reordered =>
      who == null
          ? "An object's stacking order changed."
          : "$who changed an object's stacking order.",
    CanvasActivityKind.edited => _describeEdited(entry.objectKind, who),
    CanvasActivityKind.removed => _describeCounted(entry.count, who, 'removed'),
    CanvasActivityKind.cleared => _describeCleared(entry.clearScope, who),
    CanvasActivityKind.restored => _describeCounted(
      entry.count,
      who,
      'restored',
    ),
    CanvasActivityKind.resynced => 'The canvas reloaded from the server.',
  };
}

const _clearedKindNames = {
  'stroke': 'drawings',
  'image': 'images',
  'note': 'notes',
  'shape': 'shapes',
  'text': 'text boxes',
  'edge': 'connections',
  'frame': 'frames',
  'emoji': 'emoji stamps',
  'module': 'module tiles',
};

const _objectNouns = {
  'stroke': 'a stroke',
  'image': 'an image',
  'note': 'a note',
  'shape': 'a shape',
  'text': 'a text box',
  'edge': 'a connection',
  'frame': 'a frame',
  'emoji': 'an emoji stamp',
  'module': 'a module tile',
};

String _describeEdited(String? kind, String? who) {
  final what = _objectNouns[kind] ?? 'an object';
  if (who != null) return '$who edited $what.';
  return '${what[0].toUpperCase()}${what.substring(1)} was edited.';
}

String _describeCleared(api.CanvasClearScope? scope, String? who) {
  if (scope == null || scope.isEverything) {
    return who == null ? 'The canvas was cleared.' : '$who cleared the canvas.';
  }
  if (who == null) return 'Part of the canvas was cleared.';
  final kinds = [
    for (final kind in scope.kinds) _clearedKindNames[kind] ?? kind,
  ].join(', ');
  final what = scope.kinds.isEmpty ? 'content' : kinds;
  return scope.authorId == null
      ? '$who cleared the $what.'
      : "$who cleared one person's $what.";
}

String _describePlaced(CanvasActivityEntry entry, String? who) {
  final what = _objectNouns[entry.objectKind] ?? 'an object';
  final detail = entry.detail == null ? '' : ': ${entry.detail}';
  return who == null
      ? 'Someone placed $what$detail.'
      : '$who placed $what$detail.';
}

String _describeCounted(int count, String? who, String pastParticiple) {
  final what = count == 1 ? 'An object' : '$count objects';
  final verb = count == 1 ? 'was' : 'were';
  return who == null
      ? '$what $verb $pastParticiple.'
      : '$who $pastParticiple ${what.toLowerCase()}.';
}

String _kindLabel(CanvasActivityKind kind) => switch (kind) {
  CanvasActivityKind.placed => 'placed',
  CanvasActivityKind.moved => 'moved',
  CanvasActivityKind.reordered => 'reordered',
  CanvasActivityKind.edited => 'edited',
  CanvasActivityKind.removed => 'removed',
  CanvasActivityKind.cleared => 'cleared',
  CanvasActivityKind.restored => 'restored',
  CanvasActivityKind.resynced => 'reloaded',
};
