// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The canvas's committed-content paint layers: the lattice and the
/// permanently placed ink, images, notes and shapes.
///
/// Each takes its own `repaint` listenable, which is the shape the Phase 5
/// spike's `benchmark/paint_paths.dart` proved: the painter object is
/// constructed once and a camera move repaints without any widget rebuilding.
/// `shouldRepaint` is true only for a replaced instance, which `CanvasSurface`
/// builds only when a colour changes (a theme switch).
///
/// Colours arrive as plain [Color]s from the app layer. This package does not
/// depend on the design system, the same convention every existing painter in
/// the client follows.
///
/// The ephemeral layers - this device's own in-progress stroke, everyone
/// else's in-flight strokes, and everyone's live cursors - live in
/// `canvas_live_painters.dart`, re-exported below so nothing importing this
/// file has to know about the split.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import 'canvas_ink.dart';
import 'canvas_note_layout.dart';
import 'canvas_document.dart';
import 'canvas_ink_cache.dart';
import 'canvas_object_painter.dart';
import 'canvas_snap.dart' show gridSpacingFor;

export 'canvas_live_painters.dart';

export 'canvas_object_painter.dart' hide ObjectPainter;
export 'canvas_note_layout.dart';

/// The background lattice, at a spacing quantised to the zoom so the mesh
/// keeps roughly the same density on screen at any scale.
class GridPainter extends CustomPainter {
  GridPainter({
    required this.document,
    required this.line,
    this.letterbox,
    this.sharedOutline,
  }) : super(repaint: document);

  final CanvasDocument document;
  final Color line;

  /// The tint outside the shared board; null leaves it unframed.
  final Color? letterbox;

  /// The shared area's outline, drawn only once zoomed in past it; null draws none.
  final Color? sharedOutline;

  @override
  void paint(Canvas canvas, Size size) {
    final board = document.board;
    if (board == null || letterbox == null) return _paintLattice(canvas, size);
    final camera = document.camera;
    final frame = Rect.fromLTWH(
      (board.left - camera.x) * camera.zoom,
      (board.top - camera.y) * camera.zoom,
      board.width * camera.zoom,
      board.height * camera.zoom,
    );
    canvas
      ..save()
      ..clipRect(frame);
    _paintLattice(canvas, size);
    canvas.restore();
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(frame),
      Paint()..color = letterbox!,
    );
    canvas.drawRect(
      frame,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    _paintSharedOutline(canvas);
  }

  void _paintSharedOutline(Canvas canvas) {
    final shared = document.sharedArea;
    if (sharedOutline == null || shared == null) return;
    final camera = document.camera;
    if (camera.zoom <= document.sharedFitZoom + 1e-6) return;
    canvas.drawRect(
      Rect.fromLTWH(
        (shared.left - camera.x) * camera.zoom,
        (shared.top - camera.y) * camera.zoom,
        shared.width * camera.zoom,
        shared.height * camera.zoom,
      ),
      Paint()
        ..color = sharedOutline!
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  void _paintLattice(Canvas canvas, Size size) {
    final zoom = document.camera.zoom;
    final spacing = gridSpacingFor(zoom);

    final paint = Paint()
      ..color = line
      ..strokeWidth = 1;
    // Ceil, not floor: a line before the camera would land at a negative offset, outside this painter's box.
    final firstX = (document.camera.x / spacing).ceilToDouble() * spacing;
    final firstY = (document.camera.y / spacing).ceilToDouble() * spacing;
    for (var wx = firstX;
        (wx - document.camera.x) * zoom <= size.width;
        wx += spacing) {
      final sx = (wx - document.camera.x) * zoom;
      canvas.drawLine(Offset(sx, 0), Offset(sx, size.height), paint);
    }
    for (var wy = firstY;
        (wy - document.camera.y) * zoom <= size.height;
        wy += spacing) {
      final sy = (wy - document.camera.y) * zoom;
      canvas.drawLine(Offset(0, sy), Offset(size.width, sy), paint);
    }
  }

  @override
  bool shouldRepaint(GridPainter oldDelegate) =>
      oldDelegate.line != line ||
      oldDelegate.letterbox != letterbox ||
      oldDelegate.sharedOutline != sharedOutline ||
      !identical(oldDelegate.document, document);
}

/// How faded ink paints while its save is being retried.
const double _unsavedInkAlpha = 0.45;

/// The committed ink.
class StrokePainter extends CustomPainter {
  StrokePainter({
    required this.document,
    required this.ink,
    this.inkColors = const {},
    this.noteColor,
    this.shapeColor,
    this.textFontFamily,
    this.noteSpans,
    this.textSpans,
    this.noteSpansRevision = 0,
    this.placeholderFill = const Color(0xFFB9C0C8),
    this.placeholderIcon = const Color(0xFF6C757E),
    this.elevationShadow = const [],
    this.notePalette = const NotePalette(),
  }) : super(
          repaint: Listenable.merge([
            document,
            document.elevatedObjectId,
            document.editingObjectId,
            document.imageFrames,
          ]),
        );

  final CanvasDocument document;

  /// A pen stroke's own colour, and the fallback for [noteColor] and
  /// [shapeColor] when the caller has no opinion about either - the same
  /// "cheap to omit" shape [CanvasSurface.cursorColors] already uses.
  final Color ink;

  /// Pen colours by the wire `color` key; a stroke whose key is absent here
  /// (an older or newer client's) paints in [ink] rather than vanishing.
  final Map<String, Color> inkColors;
  final Color? noteColor;
  final Color? shapeColor;

  final String? textFontFamily;

  /// How a note's text becomes spans; null paints it as plain text.
  final NoteSpanBuilder? noteSpans;

  /// How a text box's text becomes spans (inline emoji, no block markdown); null paints it as plain text.
  final NoteSpanBuilder? textSpans;

  /// Bumped by the owner when what [noteSpans] reads changes, so cached note
  /// layouts rebuild.
  final int noteSpansRevision;

  /// The muted fill and glyph stroke for an image whose bytes could not be
  /// fetched or decoded. Default to plain neutral greys so a caller with no
  /// opinion (a test, a benchmark) still gets a visible placeholder; the
  /// app layer overrides both with its own design tokens.
  final Color placeholderFill;
  final Color placeholderIcon;

  /// The shadow drawn under whichever image `document.elevatedObjectId`
  /// currently names - a plain `BoxShadow` list rather than a design-system
  /// token, this package's usual "no design-system dependency" convention.
  /// Empty draws no elevation at all, the same "pay nothing for it unwired"
  /// choice `CanvasSurface.selectionOutline` already makes.
  final List<BoxShadow> elevationShadow;

  /// The colours a note and a text box are drawn with, their default text ink included.
  final NotePalette notePalette;

  late final ObjectPainter _objects = ObjectPainter(
    palette: notePalette,
    ink: ink,
    inkColors: inkColors,
    textFontFamily: textFontFamily,
    noteSpans: noteSpans,
    textSpans: textSpans,
    noteSpansRevision: noteSpansRevision,
    elevationShadow: elevationShadow,
  );
  late final InkLayerCache _ink = InkLayerCache(
    onSettle: () {
      if (!document.isDisposed) document.refresh();
    },
  );
  final Paint _inkTexturePaint = Paint();
  bool _builtThisFrame = false;

  /// Device pixels per logical pixel, so the ink texture is as sharp as the live ink.
  double devicePixelRatio =
      ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1;

  /// Frees the note-text cache and the ink texture; a [CustomPainter] has no
  /// teardown hook of its own, so the owning surface calls this from its own
  /// `dispose`.
  void dispose() {
    _objects.noteLabels.dispose();
    _ink.dispose();
  }

  @visibleForTesting
  int get debugNoteLabelCacheSize => _objects.noteLabels.size;

  @visibleForTesting
  bool get debugHasInkTexture => _ink.hasImage;

  @visibleForTesting
  int get debugTexturesRasterised => _ink.debugRasterised;

  /// Every object drawn so far, live or into the texture: the work a benchmark counts.
  @visibleForTesting
  int debugObjectsPainted = 0;

  @override
  void paint(Canvas canvas, Size size) {
    final camera = document.camera;
    final elevated = document.elevatedObjectId.value;
    final revision = document.contentRevision;
    final still = _ink.still(camera.zoom, revision, elevated);
    _builtThisFrame = false;
    final order = document.paintOrder;
    if (_paintFromTexture(
      canvas,
      size,
      camera,
      elevated,
      still: still,
      order: order,
    )) {
      return;
    }
    // Reconcile every frame so a note culled or removed since the last paint drops its cached text.
    _objects.noteLabels.retain(_paintSlots(canvas, camera, order, elevated));
    if (!_builtThisFrame && _ink.fits(size, devicePixelRatio)) {
      _ink.settleSoon();
    }
  }

  /// Draws the committed ink as one texture plus the few objects newer than
  /// it; false when the texture cannot stand in, so the caller paints live.
  bool _paintFromTexture(
    Canvas canvas,
    Size size,
    Camera camera,
    String? elevated, {
    required ({bool content, bool camera}) still,
    required List<int> order,
  }) {
    void paintSlots(Canvas c, Camera cam, List<int> slots) =>
        _paintSlots(c, cam, slots, elevated);
    List<int>? extras;
    bool usable() {
      if (!_ink.covers(camera, size, devicePixelRatio) ||
          !_ink.reconcile(document, elevated, paintSlots)) {
        return false;
      }
      extras = _ink.extrasOf(document, order, elevated);
      if (extras == null &&
          _ink.promote(document, order, elevated, paintSlots, unsaved: true)) {
        extras = _ink.extrasOf(document, order, elevated);
      }
      return extras != null;
    }

    var ok = usable();
    if (ok &&
        still.content &&
        _ink.wantsFolding &&
        _ink.promote(document, order, elevated, paintSlots, unsaved: false)) {
      extras = _ink.extrasOf(document, order, elevated);
    }
    Set<String>? builtNotes;
    if (!ok && still.content ||
        ok && still.camera && _ink.isStretched(camera)) {
      final noteIds = <String>{};
      final built = _ink.build(
        document: document,
        camera: camera,
        size: size,
        dpr: devicePixelRatio,
        elevated: elevated,
        paintSlots: (c, cam, slots) =>
            noteIds.addAll(_paintSlots(c, cam, slots, elevated)),
      );
      _builtThisFrame = true;
      if (built) builtNotes = noteIds;
      ok = built && usable();
    }
    if (!ok) return false;
    final playing = [
      for (final id in document.playingImages)
        if (document.objectBounds(id) case final box?)
          Rect.fromLTWH(box.x, box.y, box.w, box.h),
    ];
    final liveNotes = <String>{};
    _ink.draw(
      canvas,
      camera,
      _inkTexturePaint,
      holes: playing,
      order: order,
      paintSlots: (c, cam, slots) =>
          liveNotes.addAll(_paintSlots(c, cam, slots, elevated)),
    );
    liveNotes.addAll(_paintSlots(canvas, camera, extras!, elevated));
    // A note left out of the texture still paints live from its cached text.
    if (builtNotes != null) {
      _objects.noteLabels.retain({...builtNotes, ...liveNotes});
    }
    if (_ink.isStretched(camera)) _ink.settleSoon();
    return true;
  }

  /// Paints [slots], bottom first, and returns the ids of the notes among them.
  Set<String> _paintSlots(
    Canvas canvas,
    Camera camera,
    List<int> slots,
    String? elevated,
  ) {
    final noteIds = <String>{};
    final paint = Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;

    assert(() {
      debugObjectsPainted += slots.length;
      return true;
    }());
    for (final slot in slots) {
      final stroke = document.strokeAt(slot);
      final isElevated = stroke.id == elevated;
      switch (stroke.kind) {
        case CanvasObjectKind.image:
        case CanvasObjectKind.emoji:
          _paintImage(canvas, stroke, camera, elevated: isElevated);
          continue;
        case CanvasObjectKind.note:
          noteIds.add(stroke.id);
          _objects.paintNote(
            canvas,
            stroke,
            camera,
            noteColor ?? ink,
            elevated: isElevated,
            editing: stroke.id == document.editingObjectId.value,
          );
          continue;
        case CanvasObjectKind.shape:
          _objects.paintShape(
            canvas,
            stroke,
            camera,
            shapeColor ?? ink,
            elevated: isElevated,
          );
          continue;
        case CanvasObjectKind.text:
          noteIds.add(stroke.id);
          _objects.paintText(
            canvas,
            stroke,
            camera,
            editing: stroke.id == document.editingObjectId.value,
          );
          continue;
        case CanvasObjectKind.tile:
          _paintTile(canvas, stroke, camera, elevated: isElevated);
          continue;
        // Each has a layer of its own under this one.
        case CanvasObjectKind.edge:
        case CanvasObjectKind.frame:
          continue;
        case CanvasObjectKind.stroke:
          break;
      }
      canvas.save();
      // Recentering, exactly: a screen-sized translate in Dart doubles keeps Skia's float32 rasteriser away from world coordinates.
      canvas.translate(
        (stroke.x - camera.x) * camera.zoom,
        (stroke.y - camera.y) * camera.zoom,
      );
      canvas.scale(camera.zoom);
      final color = resolveCanvasInk(inkColors, stroke.colorKey, ink);
      paint
        ..color = document.unsavedInk.contains(stroke.id)
            ? color.withValues(alpha: color.a * _unsavedInkAlpha)
            : color
        ..strokeWidth = math.max(stroke.width, minInkScreenPx / camera.zoom);
      canvas.drawPath(stroke.path, paint);
      canvas.restore();
    }
    return noteIds;
  }

  /// A live bitmap paints normally; a load that failed for good draws the
  /// placeholder, never silence, so a missing image reads as a stated fact
  /// rather than a blank the eye has to guess at. Anything still in flight
  /// (the ordinary case just after a fetch or catch-up) draws nothing yet,
  /// and the object reappears the moment [CanvasDocument.setImageBitmap]
  /// lands and repaints.
  void _paintImage(
    Canvas canvas,
    CanvasStroke stroke,
    Camera camera, {
    required bool elevated,
  }) {
    final dst = Rect.fromLTWH(
      (stroke.x - camera.x) * camera.zoom,
      (stroke.y - camera.y) * camera.zoom,
      stroke.w * camera.zoom,
      stroke.h * camera.zoom,
    );
    if (elevated) _objects.paintElevation(canvas, dst);
    final bitmap = stroke.image;
    if (bitmap == null) {
      if (stroke.imageLoadFailed) _paintImagePlaceholder(canvas, dst);
      return;
    }
    final src = Rect.fromLTWH(
      0,
      0,
      bitmap.width.toDouble(),
      bitmap.height.toDouble(),
    );
    canvas.drawImageRect(bitmap, src, dst, _imagePaint);
  }

  /// A plain muted tile with a border, the same box an image placeholder draws but without the broken-picture glyph.
  void _paintTile(
    Canvas canvas,
    CanvasStroke stroke,
    Camera camera, {
    required bool elevated,
  }) {
    final box = Rect.fromLTWH(
      (stroke.x - camera.x) * camera.zoom,
      (stroke.y - camera.y) * camera.zoom,
      stroke.w * camera.zoom,
      stroke.h * camera.zoom,
    );
    if (elevated) _objects.paintElevation(canvas, box);
    final rounded = RRect.fromRectAndRadius(box, const Radius.circular(6));
    canvas.drawRRect(rounded, Paint()..color = placeholderFill);
    canvas.drawRRect(
      rounded.deflate(0.75),
      Paint()
        ..color = placeholderIcon
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  /// Shared across images and repaints; nothing about it varies per image.
  static final Paint _imagePaint = Paint()
    ..filterQuality = FilterQuality.medium;

  /// A muted box plus a broken-picture glyph (a small square with a
  /// diagonal tear), never colour alone: the same "never one channel alone"
  /// rule this project's own presence indicators already follow, here shape
  /// against a muted fill rather than colour against a status dot.
  void _paintImagePlaceholder(Canvas canvas, Rect box) {
    final fill = Paint()..color = placeholderFill;
    final line = Paint()
      ..color = placeholderIcon
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    final rounded = RRect.fromRectAndRadius(box, const Radius.circular(6));
    canvas.drawRRect(rounded, fill);
    canvas.drawRRect(rounded.deflate(0.75), line);

    final glyphSize = math.min(box.width, box.height) * 0.32;
    if (glyphSize < 6) return;
    final glyph = Rect.fromCenter(
      center: box.center,
      width: glyphSize,
      height: glyphSize,
    );
    canvas.drawRect(glyph, line);
    canvas.drawLine(glyph.topLeft, glyph.bottomRight, line);
  }

  @override
  // A new instance only ever comes from a colour change (CanvasSurface.didUpdateWidget).
  bool shouldRepaint(StrokePainter oldDelegate) =>
      !identical(oldDelegate, this);
}
