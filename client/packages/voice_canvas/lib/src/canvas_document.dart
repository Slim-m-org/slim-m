// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a canvas surface holds: the spatial index, the camera, and the side
/// table [CanvasScene] deliberately does not carry.
///
/// A [ChangeNotifier] rather than anything Riverpod-shaped, and that is a
/// correctness property rather than a preference: a provider's value is not
/// observable until the event loop turns, so a stream physically cannot
/// deliver inside the frame that produced it. Painters take this as their
/// `repaint` listenable and no widget rebuilds when the camera moves.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/painting.dart';

import 'canvas_board.dart';
import 'canvas_edges.dart';
import 'canvas_external_pointers.dart';
import 'canvas_image_bitmaps.dart';
import 'canvas_multi_selection.dart';
import 'canvas_note_style.dart';
import 'canvas_outside_tracker.dart';
import 'canvas_paint_order.dart';
import 'canvas_placement_picks.dart';
import 'canvas_removed_ids.dart';
import 'canvas_scene.dart';
import 'canvas_smooth_path.dart';
import 'canvas_snap.dart';
import 'canvas_stroke.dart';
import 'canvas_text_box.dart';
import 'canvas_unsaved_ink.dart';
import 'spatial_grid.dart' show CullResult;

export 'canvas_note_style.dart';
export 'canvas_stroke.dart';

part 'canvas_document_board.dart';
part 'canvas_document_camera.dart';
part 'canvas_document_geometry.dart';
part 'canvas_document_queries.dart';
part 'canvas_document_selection.dart';

/// A forged width must not stretch a cull to the whole board.
const double _maxCullPad = 128;

/// The document: index, camera, strokes, and dedupe by id.
class CanvasDocument extends ChangeNotifier {
  CanvasDocument() {
    // A drag that starts and ends between two frames must still invalidate the cached ink.
    elevatedObjectId.addListener(_changed);
    editingObjectId.addListener(_changed);
    frameTitleEdit.addListener(_changed);
  }

  final CanvasScene scene = CanvasScene();

  /// Connections between objects, kept out of the scene; see `CanvasEdges`.
  late final CanvasEdges edges = CanvasEdges(this);

  /// Null past a removal or a clear: the slot address stays reserved
  /// ([UniformGrid] never renumbers) but the stroke itself is freed, which is
  /// the largest memory win available since a `Path` and its points dominate
  /// this package's footprint.
  final List<CanvasStroke?> _strokes = <CanvasStroke?>[];
  final Map<String, int> _slotById = <String, int>{};
  final Map<String, List<int>> _slotsByGroup = <String, List<int>>{};
  final PaintOrderCache _paintOrder = PaintOrderCache();
  final RemovedIds _removed = RemovedIds();

  /// Every frame object this document holds, live or not, so a frame lookup never scans the board.
  final Set<String> _frameIds = <String>{};

  /// The frame an object being dragged would land in, so the surface can outline it.
  final ValueNotifier<String?> dropTargetFrameId = ValueNotifier<String?>(null);

  /// The highest op the owner of this document has applied, or null before it
  /// follows an op stream. A placement at or below it that this document does
  /// not hold was removed since, so it must not come back from a late reply.
  int? reflectedSeq;

  Camera _camera = const Camera();
  Size _viewport = Size.zero;
  double _bottomInset = 0;
  bool _isDisposed = false;
  int _contentRevision = 0;
  double _maxStrokeWidth = 0;
  ui.Rect? _board;
  ui.Rect? _sharedArea;
  bool _atFit = true;
  ui.Rect? _openingView;
  bool _atOpening = false;

  /// True while [setCamera] is pinning the camera to `worldLimit`: the feedback that the bounded world ended.
  final ValueNotifier<bool> worldEdgeHit = ValueNotifier<bool>(false);

  /// Strokes drawn here whose save is being retried; they paint faded until the server has them.
  final unsavedInk = UnsavedInk();

  /// Marks a stroke as waiting on a retry, or as settled; repaints only on a change.
  void setUnsaved(String id, {required bool unsaved}) {
    if (_isDisposed) return;
    if (!unsavedInk.set(id, unsaved: unsaved)) return;
    _changed(_strokeById(id));
    notifyListeners();
  }

  /// Pointers `CanvasSurface` itself never receives a down event for - see
  /// `canvas_external_pointers.dart`'s own doc.
  final externalPointers = CanvasExternalPointers();

  /// Bumped whenever the set of objects changes, never when the camera moves,
  /// so an announcement can be rebuilt on content without firing at pan rate.
  final ValueNotifier<int> objectCount = ValueNotifier<int>(0);

  /// How many live objects the board cannot hold whole; see [idsOutsideBoard].
  ValueNotifier<int> get outsideBoardCount => _outside.count;
  final CanvasOutsideTracker _outside = CanvasOutsideTracker();

  /// The one object selected for a resize or reorder, or null; a notifier so the selection painter repaints with no widget rebuild.
  final ValueNotifier<String?> selectedObjectId = ValueNotifier<String?>(null);

  /// The objects picked together by a drag box or a modifier click, and the box being drawn.
  late final PlacementPicks picks =
      PlacementPicks(selectedObjectId, multiSelection.ids);
  late final CanvasMultiSelection multiSelection = CanvasMultiSelection(
    selectedObjectId,
  );

  /// The one object this client's own pointer is dragging or resizing, shorter-lived than [selectedObjectId]; the painter gives it the elevation shadow.
  final ValueNotifier<String?> elevatedObjectId = ValueNotifier<String?>(null);

  /// The note whose text is being typed in place, drawn without its text so the field is the only copy.
  final ValueNotifier<String?> editingObjectId = ValueNotifier<String?>(null);

  /// The frame whose title is being typed in place, drawn without its title so the field is the only copy.
  final ValueNotifier<String?> frameTitleEdit = ValueNotifier<String?>(null);

  /// Objects a remote preview is moving; the cached ink leaves them out and paints them live (see [holdLive]).
  final Set<String> _heldLive = <String>{};

  /// Alignment guides of a drag or resize that is snapping right now.
  final ValueNotifier<List<SnapGuide>> snapGuides = ValueNotifier(const []);

  /// Whether moves and resizes snap to the grid; set by the viewer, per device.
  final ValueNotifier<bool> snapToGrid = ValueNotifier<bool>(false);

  /// Bumped when an object already placed changes how it paints (a move, a
  /// removal, a reorder, a bitmap); a new object does not, so a cache of the
  /// committed ink can layer additions over itself instead of rebuilding.
  int get contentRevision => _contentRevision;

  /// How far a cull reaches past a box so thick ink at the screen edge still paints.
  double get cullPad => math.min(_maxStrokeWidth / 2, _maxCullPad);

  /// Half the widest pen placed so far, uncapped: how far past its box any ink can reach.
  double get maxInkReach => _maxStrokeWidth / 2;

  /// Records a change to the content, and to [stroke]'s own pixels when it names one.
  void _changed([CanvasStroke? stroke]) {
    _contentRevision++;
    stroke?.paintVersion++;
  }

  /// Whether [dispose] ran, so a timer that outlives the document can skip it.
  bool get isDisposed => _isDisposed;

  Camera get camera => _camera;

  /// The kind of the latest press, so a finger's reach follows the finger and not the window width.
  PointerDeviceKind lastPointerKind = PointerDeviceKind.mouse;

  /// The lowest zoom a wheel or pinch may aim for: the board's cover, so the view never leaves it.
  double get zoomFloor {
    final board = _board;
    if (board == null || _viewport.isEmpty) return minZoom;
    return boardZoomFloor(board, _fitView);
  }

  Size get viewport => _viewport;

  /// The dock's share of the viewport's foot; see [setBottomInset].
  double get bottomInset => _bottomInset;

  /// The viewport less the floating dock at its foot: what fitting and
  /// clamping the board aim at, while painting and culling still use all of it.
  Size get _fitView => Size(
        _viewport.width,
        math.max(
            math.min(1, _viewport.height), _viewport.height - _bottomInset),
      );

  /// How much of the viewport's foot a floating dock covers, so the fitted
  /// board sits above it and its bottom edge stays reachable.
  void setBottomInset(double inset) {
    final next = inset.isFinite ? math.max(0.0, inset) : 0.0;
    if (next == _bottomInset) return;
    _bottomInset = next;
    final board = _board;
    _camera = board != null && (_atFit || _atOpening)
        ? _homeCamera(board)
        : _clamp(_camera);
    _reculled();
  }

  /// Slots the last cull kept, in paint order.
  List<int> get paintOrder => _paintOrder.order(
        slotCount: _strokes.length,
        isAlive: (slot) => _strokes[slot]?.alive ?? false,
        compare: comparePaintOrder,
        visible: scene.visible,
      );

  /// Adds a stroke, returns the slot it already occupies, or refuses one this document was told to drop.
  /// Dedupe by id makes every fetch path safe to repeat, and `RemovedIds` stops a read in flight during a removal from resurrecting it.
  /// [overwrite] is for snapshot reads, authoritative for box and text; a live echo or placement reply can arrive after a newer move and never sets it.
  int? applyPlaced(
    CanvasStrokeInput input, {
    bool overwrite = false,
    int? snapshotSeq,
  }) {
    if (_isDisposed) return null;
    if (_removed.contains(input.id)) {
      if (!_restoredBefore(input.id, snapshotSeq)) return null;
      forgetRemoved([input.id]);
    }
    final known = _slotById[input.id];
    if (!overwrite && known == null && _alreadyReflected(input.seq)) {
      return null;
    }
    if (known != null) {
      return _refreshKnown(known, input, overwrite: overwrite);
    }
    return _addStroke(input);
  }

  int? _refreshKnown(
    int known,
    CanvasStrokeInput input, {
    required bool overwrite,
  }) {
    final existing = _strokes[known];
    // A duplicate naming a slot this document has since freed is refused.
    if (existing == null) return null;
    var reordered = false;
    // A stroke given up as failed whose commit did land comes back, with what did.
    final revived = !existing.alive;
    if (revived) {
      existing.alive = true;
      objectCount.value = objectCount.value + 1;
      _trackOutside(existing);
      _paintOrder.reordered(known);
      reordered = true;
    }
    // A repeated placement reply must not undo a reorder that landed after the original.
    if (overwrite || input.seq == 0 || input.seq > existing.seq) {
      if (existing.zIndex != input.zIndex || existing.seq != input.seq) {
        _paintOrder.reordered(known);
        reordered = true;
      }
      existing
        ..zIndex = input.zIndex
        ..seq = input.seq;
    }
    final restyled = (overwrite || revived) && _overwriteFrom(existing, input);
    // A placement reply, a live echo or a snapshot repeating what is held repaints nothing, so it must not cost the ink cache a rebuild.
    if (reordered || restyled) _changed(restyled ? existing : null);
    return known;
  }

  int _addStroke(CanvasStrokeInput input) {
    final path = smoothPolyline(input.points);
    final points = Float32List(input.points.length);
    for (var i = 0; i + 1 < input.points.length; i += 2) {
      points[i] = input.points[i] + input.x;
      points[i + 1] = input.points[i + 1] + input.y;
    }
    final slot = scene.add(
      input.x,
      input.y,
      input.x + input.w,
      input.y + input.h,
    );
    // `scene.add` hands out a dense slot in lockstep with `_strokes`.
    _strokes.add(
      CanvasStroke(
        id: input.id,
        x: input.x,
        y: input.y,
        path: path,
        points: points,
        width: input.width,
        colorKey: input.colorKey,
        zIndex: input.zIndex,
        seq: input.seq,
        authorId: input.authorId,
        kind: input.kind,
        w: input.w,
        h: input.h,
        attachmentId: input.attachmentId,
        text: input.text,
        textSize: input.textSize,
        shapeKind: input.shapeKind,
        groupId: input.groupId,
        flipX: input.flipX,
        flipY: input.flipY,
        fontSize: input.fontSize,
        tileKey: input.tileKey,
        noteStyle: input.noteStyle,
        frameId: input.frameId,
      ),
    );
    if (input.groupId case final group?) {
      (_slotsByGroup[group] ??= <int>[]).add(slot);
    }
    _slotById[input.id] = slot;
    if (input.kind == CanvasObjectKind.frame) _frameIds.add(input.id);
    _maxStrokeWidth = math.max(_maxStrokeWidth, input.width);
    _trackOutside(_strokes[slot]);
    objectCount.value = objectCount.value + 1;
    _paintOrder.added(slot);
    return slot;
  }

  late final CanvasImageBitmaps _bitmaps = CanvasImageBitmaps(
    live: (id) {
      final slot = _slotById[id];
      final stroke = slot == null ? null : _strokes[slot];
      return stroke != null && stroke.alive ? stroke : null;
    },
    changed: (stroke) {
      _changed(stroke);
      notifyListeners();
    },
  );

  /// Ids of the images a player is swapping frames into, see [setImageFrame].
  Set<String> get playingImages => _bitmaps.playing;

  /// Notifies on each frame swapped by [setImageFrame], which leaves the document's own listeners alone.
  Listenable get imageFrames => _bitmaps.frames;

  /// Swaps the next frame of an animation into a live image object.
  void setImageFrame(String id, ui.Image image) => _bitmaps.frame(id, image);

  /// Says the frames of [id] have stopped coming.
  void endImageFrames(String id) => _bitmaps.endFrames(id);

  /// Attaches a decoded bitmap to a live image object, disposing it if the object died meanwhile.
  void setImageBitmap(String id, ui.Image image) => _bitmaps.attach(id, image);

  /// Marks a live image as one whose bytes could not be fetched.
  void markImageLoadFailed(String id) => _bitmaps.markFailed(id);

  /// Frees a live object's decoded bitmap without removing the object; the app's bounded decode cache calls it.
  void evictImageBitmap(String id) => _bitmaps.evict(id);

  /// Marks a stroke as never having landed.
  ///
  /// A different thing from [removeObject]: this means "this commit never
  /// landed", not "this was removed", and the grid keeps the slot rather
  /// than freeing it, since a failed commit never occupied a real object's
  /// address the server could later name.
  void kill(String id) {
    if (_isDisposed) return;
    final slot = _slotById[id];
    final stroke = slot == null ? null : _strokes[slot];
    if (slot == null || stroke == null || !stroke.alive) return;
    stroke.alive = false;
    unsavedInk.set(id, unsaved: false);
    _releaseSelection(id);
    _trackOutside(stroke);
    objectCount.value = objectCount.value - 1;
    _paintOrder.removed(slot);
    _changed(stroke);
  }

  /// True for an id taken off the board by a removal, as opposed to [kill]'s
  /// never-landed one.
  bool wasRemoved(String id) => _removed.contains(id);

  /// Removes a placed object by id, or records the id as removed even if never held, closing the in-flight-viewport-page race.
  /// A no-op for an id already removed or never placed, so a replayed batch costs nothing.
  void removeObject(String id, {int? seq}) {
    if (_isDisposed) return;
    _removed.add(id, seq: seq);
    edges.objectRemoved(id, seq);
    final slot = _slotById[id];
    if (slot != null) _freeSlot(slot);
  }

  /// Removes every stroke placed at or below [beforeSeq]; the `0 <` guard spares a local stroke (`seq: 0` until confirmed) so a clear in flight does not erase ink as it is drawn.
  /// [kinds] and [authorId] narrow it like a scoped clear, [opSeq] is the clear's own seq when known, and [spare] names locked objects left standing.
  void clearBelow(
    int beforeSeq, {
    Set<CanvasObjectKind> kinds = const {},
    String? authorId,
    int? opSeq,
    Set<String> spare = const {},
  }) {
    final cleared = <String>{};
    for (var slot = 0; slot < _strokes.length; slot++) {
      final stroke = _strokes[slot];
      if (stroke == null || stroke.seq <= 0 || stroke.seq > beforeSeq) continue;
      if (kinds.isNotEmpty && !kinds.contains(stroke.kind)) continue;
      if (authorId != null && stroke.authorId != authorId) continue;
      if (spare.contains(stroke.id)) continue;
      _removed.add(stroke.id, seq: opSeq);
      cleared.add(stroke.id);
      _freeSlot(slot);
    }
    edges.cleared(cleared, beforeSeq, kinds, authorId, opSeq, spare);
  }

  /// Everyone who authored an object still on the board.
  Set<String> authorIds() => {
        for (final stroke in _strokes)
          if (stroke != null && stroke.alive && stroke.authorId != null)
            stroke.authorId!,
      };

  /// Records that the server numbered the removal of [ids] as [seq].
  void confirmRemoved(Iterable<String> ids, int seq) {
    _removed.confirm(ids, seq);
    edges.confirmRemoved(ids, seq);
  }

  /// Drops ids from the removed-id tombstone set after a restore, so a later fetch can land again.
  /// The stale `_slotById` entry goes too: `applyPlaced` refuses a duplicate naming a freed slot even when the id is no longer tombstoned.
  void forgetRemoved(Iterable<String> ids) {
    final restored = ids.toSet();
    if (restored.isEmpty) return;
    _removed.removeAll(restored);
    edges.forgetRemoved(restored);
    // A live or killed stroke keeps its address, or the next read would add a second copy.
    _slotById.removeWhere(
      (id, slot) => restored.contains(id) && _strokes[slot] == null,
    );
  }

  /// Empties this document entirely: every stroke, the removed-id
  /// tombstones, and the spatial index. Used only for a hard reset of the
  /// whole canvas pane, never for an ordinary removal or clear - the camera
  /// is deliberately untouched, so a reset does not also throw the person's
  /// pan and zoom away.
  void reset() {
    if (_isDisposed) return;
    _disposeImages();
    _strokes.clear();
    _slotById.clear();
    _slotsByGroup.clear();
    _frameIds.clear();
    dropTargetFrameId.value = null;
    _paintOrder.clear();
    _removed.clear();
    edges.reset();
    unsavedInk.clear();
    scene.reset();
    _outside.clear();
    objectCount.value = 0;
    selectedObjectId.value = null;
    multiSelection.clear();
    elevatedObjectId.value = null;
    _heldLive.clear();
    _maxStrokeWidth = 0;
    _changed();
    notifyListeners();
  }

  void _freeSlot(int slot) {
    final stroke = _strokes[slot];
    if (stroke == null) return;
    unsavedInk.set(stroke.id, unsaved: false);
    _releaseSelection(stroke.id);
    scene.remove(slot);
    _outside.forget(stroke.id);
    stroke.image?.dispose();
    _strokes[slot] = null;
    _frameIds.remove(stroke.id);
    _forgetGroupSlot(stroke.groupId, slot);
    // A killed stroke was already counted out.
    if (stroke.alive) objectCount.value = objectCount.value - 1;
    _paintOrder.removed(slot);
    _changed();
  }

  @visibleForTesting
  int get debugGroupSlotCount =>
      _slotsByGroup.values.fold(0, (sum, slots) => sum + slots.length);

  void _forgetGroupSlot(String? group, int slot) {
    if (group == null) return;
    final members = _slotsByGroup[group];
    if (members == null) return;
    members.remove(slot);
    if (members.isEmpty) _slotsByGroup.remove(group);
  }

  void _disposeImages() {
    for (final stroke in _strokes) {
      stroke?.image?.dispose();
    }
  }

  /// Re-culls against the current camera and repaints; separate from [applyPlaced] so a snapshot of hundreds of objects costs one cull and one repaint.
  void refresh() => _reculled();

  void _reculled() {
    if (_isDisposed) return;
    final board = _board;
    final view = board == null ? worldView : worldView.intersect(board);
    final pad = cullPad;
    scene.setViewport(
      view.left - pad,
      view.top - pad,
      view.right + pad,
      view.bottom + pad,
    );
    notifyListeners();
  }

  /// A closed board takes no more writes: a server answer can still be on its
  /// way when the canvas closes, and lands here.
  @override
  void notifyListeners() {
    if (!_isDisposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _disposeImages();
    objectCount.dispose();
    _outside.dispose();
    multiSelection.dispose();
    selectedObjectId.dispose();
    elevatedObjectId.dispose();
    editingObjectId.dispose();
    frameTitleEdit.dispose();
    _bitmaps.frames.dispose();
    snapGuides.dispose();
    dropTargetFrameId.dispose();
    snapToGrid.dispose();
    worldEdgeHit.dispose();
    unsavedInk.dispose();
    edges.dispose();
    scene.dispose();
    super.dispose();
  }
}
