// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Places a note or a shape: one request, no serial queue - the same
/// direct-await shape `CanvasImagePaste` already uses for a pasted image,
/// right for a one-off placement rather than the continuous stream
/// `CanvasCommitQueue` exists to serialize a pen's many segments through.
///
/// Deliberately no `CanvasStrokePreviewRelay` frame from either verb: the
/// relay previews a pen stroke's own draft points as they are drawn, and a
/// note or a shape is never drawn at all - a shape is placed at its default
/// box in one request, and a note's text is composed in a sheet with
/// nothing sent until submit, so there is no in-progress state on the wire
/// for anyone else to watch. `CanvasSurface` enforces this structurally: its
/// `onDraftPoint`/`onDraftEnded` callbacks only ever fire for
/// `CanvasTool.pen`, see its own `_down`/`_move`/`_up` switches.
library;

import 'package:flutter/painting.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../ids.dart';
import '../../screen_overlay/providers/stamp_content.dart';
import 'canvas_forbidden_message.dart';
import '../providers/canvas_object_op_chain.dart';
import '../providers/canvas_text_props.dart';
import '../widgets/canvas_text_content.dart';
import '../widgets/canvas_note_sizing.dart';
import 'canvas_retry.dart';
import 'canvas_sync.dart';

/// A note's default box: wide enough for a few sentences before wrapping,
/// tall enough that a short note is not mostly empty padding - the floor
/// [noteBoxFor] grows a longer note's height past, never the ceiling.
const double defaultNoteWidth = noteReferenceWidth;
const double defaultNoteHeight = noteReferenceHeight;

/// A shape's default box, centered on the tapped point. Not square, so a
/// freshly placed rectangle or ellipse reads as a shape rather than a dot,
/// and a line or an arrow (the box's own diagonal) is visibly diagonal.
const double defaultShapeWidth = 180;
const double defaultShapeHeight = 120;

/// A frame's default box: room for a few notes side by side.
const double defaultFrameWidth = 480;
const double defaultFrameHeight = 320;

/// How wide a tapped note, shape or frame looks on screen, in logical pixels, so a new object is small against the board whatever the zoom.
const double defaultNoteScreenWidth = 170;

/// The smallest share of a default box a high zoom shrinks it to.
const double minDefaultBoxScale = 1 / 3;

/// What a default box is scaled by at [zoom]: the size that looks [defaultNoteScreenWidth] wide, never past the world default and never under its floor.
double defaultBoxScale(double zoom) => zoom <= 0
    ? 1
    : (defaultNoteScreenWidth / zoom / defaultNoteWidth).clamp(
        minDefaultBoxScale,
        1.0,
      );

/// A module tile's default box: a third of the shared area wide, 4:3, room for a board and its controls.
const double defaultModuleTileWidth = 640;
const double defaultModuleTileHeight = 480;

/// How a typed note or text box is sent: under an id its editor chose, and until the account that typed it is gone.
class TypedPlacement {
  const TypedPlacement({
    this.id,
    this.stopped,
    this.deleted,
    this.removed,
    this.onSpent,
  });

  final String? id;

  final bool Function()? stopped;

  /// Whether the person deleted it while it waited for the one before it.
  final bool Function()? deleted;

  /// Whether the board heard that someone took it away since it was sent; another try would bring it back.
  final bool Function()? removed;

  /// For text sent before under [id] and not known to have landed: called when it had, and was removed since. False when that is a refusal.
  final bool Function()? onSpent;
}

extension on TypedPlacement {
  bool get ends => (stopped?.call() ?? false) || (removed?.call() ?? false);
}

class _PlaceRequest {
  const _PlaceRequest(this.kind, this.box, this.props);

  final String kind;
  final Rect box;
  final Map<String, dynamic> props;
}

class CanvasQuickPlacement {
  CanvasQuickPlacement({
    required this.client,
    required this.channelId,
    required this.document,
    required this.timedOutUntil,
    this.authorId = _noAuthor,
    this.clearedSincePlacement = _neverCleared,
  });

  static bool _neverCleared(api.CanvasObject object) => false;

  static String? _noAuthor() => null;

  /// Who the optimistic copy shows as the author of, until the reply says.
  final String? Function() authorId;

  /// Whether a clear already applied here swept the object while its reply was in flight.
  final bool Function(api.CanvasObject object) clearedSincePlacement;

  bool _inFlight = false;

  /// Typed objects go out one after another, so they stack in the order they were written.
  final _typedOrder = ObjectOpChain();

  /// How the board lays a note's text out, so a new note is as tall as its rendered Markdown.
  NoteSpanBuilder? noteSpans;

  /// How the board draws a text box's text, which sizes a new one.
  NoteSpanBuilder? textSpans;

  final api.SlimmApi client;
  final String channelId;
  final CanvasDocument document;

  /// The caller's own current timeout deadline, Unix milliseconds or null,
  /// read fresh on every refusal rather than captured once at construction -
  /// `CanvasCommitQueue` carries the same shaped field for the same reason.
  final int? Function() timedOutUntil;

  /// Places a note carrying [text], centered at [world]. Text is set once
  /// here and never again - see [CanvasStrokeInput.text]'s own doc for why
  /// there is no edit verb to revise it later. The box is sized to [text]
  /// by [noteBoxFor] rather than the fixed default, so a long note simply
  /// fits instead of clipping inside a box that never grew for it.
  Future<api.CanvasObject?> placeNote(
    Offset world,
    String text, {
    Size? draggedSize,
    CanvasNoteStyle style = const CanvasNoteStyle(),
    TypedPlacement typed = const TypedPlacement(),
    required void Function(String message) onError,
  }) {
    final scale = defaultBoxScale(document.camera.zoom);
    final width = draggedSize?.width ?? defaultNoteWidth * scale;
    final fontSize = noteFontSizeForWidth(width);
    final box = noteBoxFor(
      text,
      width: width,
      minHeight: draggedSize?.height ?? defaultNoteHeight * scale,
      fit: document.board?.size,
      fontSize: noteTextSizeOf(fontSize, style),
      spans: noteSpans,
    );
    return _place(
      kind: 'note',
      world: world,
      w: box.width,
      h: box.height,
      props: {
        'text': text,
        for (final entry in style.toWire().entries)
          if (entry.value != null) entry.key: entry.value,
      },
      typed: typed,
      onError: onError,
    );
  }

  /// Places an untitled frame centred at [world], sized to [draggedSize] when the gesture was a drag.
  Future<api.CanvasObject?> placeFrame(
    Offset world, {
    Size? draggedSize,
    required void Function(String message) onError,
  }) {
    final scale = defaultBoxScale(document.camera.zoom);
    return _place(
      kind: 'frame',
      world: world,
      w: draggedSize?.width ?? defaultFrameWidth * scale,
      h: draggedSize?.height ?? defaultFrameHeight * scale,
      props: const {},
      onError: onError,
    );
  }

  /// Places a text box carrying [props] with its top left at [world], sized to the text.
  Future<api.CanvasObject?> placeText(
    Offset world,
    CanvasTextProps props, {
    TypedPlacement typed = const TypedPlacement(),
    required void Function(String message) onError,
  }) {
    final box = textBoxFor(props, spans: textSpans);
    return _place(
      kind: 'text',
      world: world + Offset(box.width / 2, box.height / 2),
      w: box.width,
      h: box.height,
      props: props.toWire(),
      typed: typed,
      onError: onError,
    );
  }

  /// Places a [shapeKind] shape centered at [world], sized to [draggedSize]
  /// when the placement gesture was a drag rather than a tap - null keeps
  /// the fixed default box a tap has always placed.
  Future<api.CanvasObject?> placeShape(
    Offset world,
    CanvasShapeKind shapeKind, {
    Size? draggedSize,
    bool flipX = false,
    bool flipY = false,
    required void Function(String message) onError,
  }) {
    final scale = defaultBoxScale(document.camera.zoom);
    return _place(
      kind: 'shape',
      world: world,
      w: draggedSize?.width ?? defaultShapeWidth * scale,
      h: draggedSize?.height ?? defaultShapeHeight * scale,
      props: {
        'shape': canvasShapeKindToWire(shapeKind),
        if (flipX) 'flip_x': true,
        if (flipY) 'flip_y': true,
      },
      onError: onError,
    );
  }

  /// Places [stamp] centred at [world], its longest side [side]; a picture keeps the shape [aspect], its width over its height.
  Future<api.CanvasObject?> placeStamp(
    Offset world,
    StampContent stamp, {
    required double side,
    double aspect = 1,
    required void Function(String message) onError,
  }) => _place(
    kind: stamp is EmojiStamp ? 'emoji' : 'image',
    world: world,
    w: aspect >= 1 ? side : side * aspect,
    h: aspect >= 1 ? side / aspect : side,
    props: switch (stamp) {
      EmojiStamp(:final key) => {'emoji': key},
      PictureStamp(:final attachmentId, :final animated) => {
        'attachment': attachmentId,
        if (animated) 'animated': true,
      },
    },
    onError: onError,
  );

  /// Places [offer]'s module tile centred at [world], at the default tile box.
  Future<api.CanvasObject?> placeModuleTile(
    Offset world,
    api.CanvasTileOffer offer, {
    required void Function(String message) onError,
  }) => _place(
    kind: api.canvasModuleTileKind,
    world: world,
    w: defaultModuleTileWidth,
    h: defaultModuleTileHeight,
    props: offer.props,
    onError: onError,
  );

  Future<api.CanvasObject?> _place({
    required String kind,
    required Offset world,
    required double w,
    required double h,
    required Map<String, dynamic> props,
    TypedPlacement? typed,
    required void Function(String message) onError,
  }) async {
    // A second tap while one is still being saved would place a second copy; typed text waits its turn instead.
    if (typed == null && _inFlight) {
      onError('Still saving the last item.');
      return null;
    }
    final box = document.placeOnBoard(
      Rect.fromCenter(center: world, width: w, height: h),
    );
    final id = typed?.id ?? newCanvasObjectId();
    // A new object lands inside the frame its centre is over, the way a drop does.
    final inFrame = CanvasFrames(
      document,
    ).dropTarget(id, box, isFrame: kind == 'frame');
    final request = _PlaceRequest(kind, box, {
      ...props,
      canvasFrameKey: ?inFrame,
    });
    _show(id, request);
    if (typed != null) {
      return _typedOrder.run(
        channelId,
        () => _sendTyped(id, request, typed, onError),
      );
    }
    _inFlight = true;
    try {
      return await _send(id, request);
    } on api.ApiException catch (error) {
      _refuse(id, error, onError);
      return null;
    } finally {
      _inFlight = false;
    }
  }

  Future<api.CanvasObject?> _sendTyped(
    String id,
    _PlaceRequest request,
    TypedPlacement typed,
    void Function(String message) onError,
  ) async {
    if (typed.stopped?.call() ?? false) return null;
    if (typed.deleted?.call() ?? false) return null;
    try {
      return await _send(id, request, typed: typed);
    } on api.ApiException catch (error) {
      if (typed.ends) {
        _takeOff(id);
        return null;
      }
      final spent = _wasRemoved(error) && (typed.onSpent?.call() ?? false);
      spent ? _takeOff(id) : _refuse(id, error, onError);
      return null;
    }
  }

  /// The number the server gave [id], or 0 while the board has not heard that it landed.
  int _seqOnBoard(String id) => document.isDisposed ? 0 : document.liveSeq(id);

  static bool _wasRemoved(api.ApiException error) =>
      error is api.ConflictException &&
      error.message.contains('that object was removed');

  Future<api.CanvasObject> _send(
    String id,
    _PlaceRequest request, {
    TypedPlacement? typed,
  }) async {
    final box = request.box;
    final api.CanvasObject placed;
    try {
      placed = await retryCanvasRequest(
        () => client.placeCanvasObject(
          channelId,
          id: id,
          kind: request.kind,
          x: box.left,
          y: box.top,
          w: box.width,
          h: box.height,
          props: request.props,
        ),
        giveUp: () => typed?.ends ?? false,
      );
    } on api.ApiException catch (error, stack) {
      final seq = _seqOnBoard(id);
      if (seq == 0) rethrow;
      api.AppLog.swallowed(
        api.LogTag.ui,
        'place object: heard of it on the board instead',
        error,
        stack,
      );
      // Only the reply was lost. What an earlier try under this id said is not known, so the text is sent once more.
      final props = typed?.onSpent == null ? request.props : const {'text': ''};
      return _objectOf(id, request, seq: seq, props: props);
    }
    if (document.isDisposed) return placed;
    final input = canvasStrokeInputFrom(placed);
    if (clearedSincePlacement(placed)) {
      document
        ..removeObject(id)
        ..refresh();
    } else if (input != null) {
      document
        ..applyPlaced(input, snapshotSeq: input.seq)
        ..refresh();
    }
    return placed;
  }

  void _refuse(
    String id,
    api.ApiException error,
    void Function(String message) onError,
  ) {
    if (document.isDisposed) return;
    _takeOff(id);
    onError(_explain(error, timedOutUntil()));
  }

  void _takeOff(String id) {
    if (document.isDisposed) return;
    document
      ..kill(id)
      ..refresh();
  }

  /// Shows the object at once under its final id; the reply then settles its order.
  void _show(String id, _PlaceRequest request) {
    if (document.isDisposed) return;
    document.picks.requested(id);
    // Over what an earlier try left under the same id, and as landed as that was.
    final input = canvasStrokeInputFrom(
      _objectOf(id, request, seq: _seqOnBoard(id)),
    );
    if (input == null) return;
    // Removed or not: whether the id can still be used is the server's to say.
    document
      ..forgetRemoved([id])
      ..applyPlaced(input, overwrite: true)
      ..refresh();
  }

  api.CanvasObject _objectOf(
    String id,
    _PlaceRequest request, {
    int seq = 0,
    Map<String, dynamic>? props,
  }) => api.CanvasObject(
    id: id,
    kind: request.kind,
    zIndex: provisionalLocalZIndex,
    x: request.box.left,
    y: request.box.top,
    w: request.box.width,
    h: request.box.height,
    props: props ?? request.props,
    authorId: authorId(),
    seq: seq,
    createdAt: 0,
  );

  static String _explain(api.ApiException error, int? timedOutUntil) =>
      switch (error) {
        api.ForbiddenException() => canvasDrawForbiddenMessage(timedOutUntil),
        api.ConflictException() =>
          _wasRemoved(error)
              ? 'That was removed while it was being saved.'
              : 'This canvas is full.',
        api.BadRequestException() => 'That was refused as too large.',
        _ => 'That could not be placed.',
      };
}
