// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Pastes a clipboard image onto the canvas: decode, upload, place, and
/// attach the decoded bitmap directly - the bytes this call already holds
/// in memory, never re-fetched from the server it was just sent to.
///
/// Reuses the composer's own clipboard seam (`composer_clipboard_paste.dart`)
/// rather than a second one: `hasClipboardImage`/`readClipboardImage` are
/// real on iOS, Android and Linux desktop, and `startClipboardImagePaste` is
/// the same event-driven route the composer's long-press-and-Paste flow uses
/// on iOS and web. Nothing here is composer-specific in its signature, so
/// there is no new platform channel and no new native code.
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_voice_canvas/voice_canvas.dart';

import '../../../ids.dart';
import '../../../providers/bounded_image_decode.dart';
import '../../composer/widgets/composer_clipboard_image.dart';
import '../../composer/widgets/composer_clipboard_paste.dart';
import 'canvas_forbidden_message.dart';
import 'canvas_image_hydrator.dart';
import 'canvas_sync.dart';

/// Longest side, in world units, a pasted image is scaled to fit within.
/// Well under `MAX_OBJECT_EXTENT` (8192), and generous enough that a normal
/// screenshot lands at a size worth looking at without dwarfing the board;
/// an image smaller than this is never scaled up.
const double maxPastedImageSide = 1024;

/// Owns every route a clipboard image can reach this pane through - a
/// toolbar button, Ctrl+V, and the native edit-menu/DOM listener - and what
/// happens once bytes arrive: decode, upload, place.
class CanvasImagePaste {
  CanvasImagePaste({
    required this.client,
    required this.channelId,
    required this.document,
    required this.onPlaced,
    required this.onError,
    required this.timedOutUntil,
    required this.mayPlace,
    this.refusal = _takesFiles,
    this.onBitmapAttached,
  });

  static String? _takesFiles() => null;

  final api.SlimmApi client;
  final String channelId;
  final CanvasDocument document;

  /// The caller's own current timeout deadline, Unix milliseconds or null,
  /// read fresh on every refusal rather than captured once at construction -
  /// `CanvasCommitQueue` carries the same shaped field for the same reason.
  final int? Function() timedOutUntil;

  /// Called once a paste is placed and confirmed, carrying its id so the
  /// caller can select it directly rather than merely switch tools - the
  /// thing worth doing immediately after, and the same closing move
  /// `canvas_pane_gestures.dart`'s `_selectPlaced` makes for a placed note
  /// or shape.
  final ValueChanged<String> onPlaced;

  /// A sentence to show, or null to clear a previously shown one.
  final void Function(String? message) onError;

  /// Whether this viewer may place right now, asked before any decode or
  /// upload: the platform's own paste route reaches here with no key or tool
  /// in between, and an upload the place then refuses is left orphaned.
  final bool Function() mayPlace;

  /// Why this channel takes no file from the caller, else null.
  final String? Function() refusal;

  /// Told when a decoded paste becomes an object's bitmap, so the image budget counts it.
  final void Function(String id, ui.Image image)? onBitmapAttached;

  /// Registers the event-driven route: call once when this pane mounts.
  void start() => startClipboardImagePaste(_handleNativePaste);

  /// Unregisters it: call once when this pane unmounts. Passing
  /// [_handleNativePaste] back is what lets `stopClipboardImagePaste` tell
  /// this call apart from a *different* caller's still-active registration
  /// - see that function's own doc for the race a bare, argument-less stop
  /// used to lose.
  void stop() {
    _stopped = true;
    stopClipboardImagePaste(_handleNativePaste);
  }

  bool _stopped = false;

  /// The Ctrl+V/Cmd+V route: a no-op wherever
  /// `pasteKeystrokeReadsClipboardImage` is false (iOS, which has the native
  /// route below instead).
  Future<void> pasteFromKeystroke() =>
      pasteClipboardImageFromKeystroke(_stage, onError);

  /// Places a picked or dropped image file, the same way a paste lands.
  Future<void> placeFile(Uint8List bytes, String filename, {ui.Offset? at}) =>
      _stage(bytes, filename, at: at);

  void _handleNativePaste(Uint8List bytes, String filename) =>
      unawaited(_stage(bytes, filename));

  bool _staging = false;

  Future<void> _stage(Uint8List bytes, String filename, {ui.Offset? at}) async {
    // A repeated Ctrl+V while one image is still uploading would place it twice.
    if (_staging || !mayPlace()) return;
    if (refusal() case final reason?) return onError(reason);
    _staging = true;
    final id = newCanvasObjectId();
    // Now, not at the upload's end: what is picked during it stays selected.
    document.picks.requested(id);
    try {
      final placed = await _place(id, bytes, filename, at: at);
      if (placed != null && !_stopped) onPlaced(placed.id);
    } finally {
      _staging = false;
    }
  }

  /// Decodes [bytes], uploads them, and places an image object centered on
  /// [at], or on the document's current view when [at] is null. On success,
  /// applies the placed object and hands it the already-decoded bitmap
  /// directly - no second fetch and decode of what this call already holds.
  Future<api.CanvasObject?> _place(
    String id,
    Uint8List bytes,
    String filename, {
    ui.Offset? at,
  }) async {
    onError(null);
    final decoded = await _decode(bytes);
    if (decoded == null) return null;
    if (_stopped) {
      decoded.dispose();
      return null;
    }

    final attachment = await _upload(bytes, filename, decoded);
    if (attachment == null) return null;
    if (_stopped) {
      decoded.dispose();
      return null;
    }

    final placed = await _placeObject(id, decoded, attachment, at);
    if (placed == null) return null;
    if (_stopped) {
      decoded.dispose();
      return null;
    }

    final input = canvasStrokeInputFrom(placed);
    if (input == null) {
      // Never expected, but a decode mismatch here must not leak the bitmap.
      decoded.dispose();
      return placed;
    }
    document
      ..applyPlaced(input)
      ..setImageBitmap(placed.id, decoded)
      ..refresh();
    onBitmapAttached?.call(placed.id, decoded);
    return placed;
  }

  Future<ui.Image?> _decode(Uint8List bytes) async {
    try {
      return await decodeBoundedImage(
        bytes,
        maxSide: maxHydratedImageSide,
        maxSourcePixels: maxHydratedSourcePixels,
      );
    } on ImageTooLargeException {
      if (!_stopped) onError('That image is too large.');
      return null;
    } catch (error, stack) {
      api.AppLog.swallowed(
        api.LogTag.ui,
        'The pasted image would not decode; the user was told',
        error,
        stack,
      );
      if (!_stopped) onError('That image could not be read.');
      return null;
    }
  }

  Future<api.Attachment?> _upload(
    Uint8List bytes,
    String filename,
    ui.Image decoded,
  ) async {
    try {
      return await client.uploadAttachment(
        bytes,
        filename: filename,
        channelId: channelId,
      );
    } on api.ApiException catch (e) {
      decoded.dispose();
      if (!_stopped) {
        onError(switch (e) {
          api.ServerException(statusCode: 413) =>
            'That image is too big to upload.',
          api.ServerException(statusCode: 507) =>
            'This server has no storage left. Tell an admin.',
          _ => 'That image could not be uploaded.',
        });
      }
      return null;
    }
  }

  Future<api.CanvasObject?> _placeObject(
    String id,
    ui.Image decoded,
    api.Attachment attachment,
    ui.Offset? at,
  ) async {
    final scale = _fitScale(decoded.width, decoded.height);
    final w = decoded.width * scale;
    final h = decoded.height * scale;
    final center = at ?? document.worldView.center;
    final box = document.placeOnBoard(
      ui.Rect.fromCenter(center: center, width: w, height: h),
    );
    final inFrame = CanvasFrames(document).dropTarget(id, box);
    try {
      return await client.placeCanvasObject(
        channelId,
        id: id,
        kind: 'image',
        x: box.left,
        y: box.top,
        w: box.width,
        h: box.height,
        props: {
          'attachment': attachment.id,
          'content_type': attachment.contentType,
          'width': decoded.width,
          'height': decoded.height,
          canvasFrameKey: ?inFrame,
        },
      );
    } on api.ApiException catch (error) {
      decoded.dispose();
      if (!_stopped) onError(_explain(error, timedOutUntil()));
      return null;
    }
  }

  static double _fitScale(int naturalWidth, int naturalHeight) {
    final longest = math.max(naturalWidth, naturalHeight).toDouble();
    if (longest <= maxPastedImageSide || longest == 0) return 1;
    return maxPastedImageSide / longest;
  }

  static String _explain(api.ApiException error, int? timedOutUntil) =>
      switch (error) {
        api.ForbiddenException() => canvasDrawForbiddenMessage(timedOutUntil),
        api.ConflictException() => 'This canvas is full.',
        api.BadRequestException() => 'That image was refused.',
        _ => 'That image could not be pasted.',
      };
}
