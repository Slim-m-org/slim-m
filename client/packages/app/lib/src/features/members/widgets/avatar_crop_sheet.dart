// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Square-crops a picked image before it is uploaded as an avatar.
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../messages/widgets/image_downscale.dart';
import 'package:slimm_api/api.dart' show AppLog, LogTag, reportFailure;

/// The edge of the encoded result, in pixels.
///
/// A phone photo is routinely 3 to 5 MB and the server caps an avatar at 2 MB,
/// so uploading the picked file unchanged failed for most real pictures. This
/// re-encodes at a size an avatar is ever drawn at, which lands far under the
/// cap as a side effect of doing the crop the user asked for.
const int _outputEdge = 512;

/// Ceiling on the intermediate capture, in pixels.
///
/// The capture is held in memory as raw pixels, so this is 64 MB at 4 bytes a
/// pixel and the reason the source's own size does not set it. 4096 is already
/// 8x the output edge, past which the minification below has nothing left to
/// recover.
const int _maxCaptureEdge = 4096;

/// The shorter side, in pixels, of the image encoded in [bytes].
///
/// Tries [ui.ImageDescriptor] first, which reads it from the header without
/// a decode. That throws `UnsupportedError` unconditionally on the web
/// engine - not only for a picture with a genuinely unreadable header - so
/// every web upload used to fall back to a guess instead of the source's
/// real size, silently rastering straight to the output edge and reintroducing
/// the soft, bilinear-stretched picture this file otherwise avoids. The
/// fallback here decodes the picture instead of guessing: extra cost on the
/// path that would otherwise skip it, but no cost at all against what
/// `Image.memory` already pays to show the same bytes on screen, and no
/// guess to be wrong about.
///
/// A public top-level function, rather than staying inline in the sheet's
/// state, exists so a test can call it directly: a test running on the VM
/// has no way to trigger the real web throw by feeding it a bad picture,
/// since a header the VM's own decoder cannot parse cannot be displayed by
/// the sheet either. Exercising this function alone is what lets a VM test
/// cover the fallback that is every web caller's only path.
@visibleForTesting
Future<int?> sourceHeaderEdge(Uint8List bytes) async {
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    final shorter = math.min(descriptor.width, descriptor.height);
    descriptor.dispose();
    return shorter;
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.media,
      'Could not read the size of the picked picture',
      error,
      stack,
    );
    return decodedSourceEdge(bytes);
  }
}

/// [sourceHeaderEdge]'s fallback: the shorter side of an actual decode of
/// [bytes], or null if the picture cannot be decoded at all. Exposed
/// separately, and also `@visibleForTesting`, so a test can confirm this
/// reaches the same real answer [sourceHeaderEdge] would from a readable
/// header, rather than only confirming that some fallback ran.
@visibleForTesting
Future<int?> decodedSourceEdge(Uint8List bytes) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final shorter = math.min(frame.image.width, frame.image.height);
    frame.image.dispose();
    codec.dispose();
    return shorter;
  } catch (error, stack) {
    AppLog.swallowed(
      LogTag.media,
      'Could not read the size of the picked picture',
      error,
      stack,
    );
    return null;
  }
}

/// Shows [bytes] in a viewport the user can pan and zoom, and returns the
/// cropped PNG, or null if they backed out. A wider [aspect] (width over
/// height) crops a banner; it is encoded [_bannerOutputWidth] wide. When less
/// of it will be drawn, [shownAspect] dims what stays out of sight, [shownHint]
/// says so, and [narrowestShown] adds the sides a narrower box leaves out.
/// [over] is drawn in the frame and left out of the crop.
Future<Uint8List?> showAvatarCropSheet(
  BuildContext context,
  Uint8List bytes, {
  bool circular = true,
  double aspect = 1,
  double? shownAspect,
  double? narrowestShown,
  String shownHint = 'The card shows the clear part.',
  String title = 'Crop your picture',
  Widget? over,
}) {
  return showAppSheet<Uint8List>(
    context,
    maxWidth: 520,
    builder: (_) => _AvatarCropSheet(
      title: title,
      bytes: bytes,
      circular: circular,
      aspect: aspect,
      shownAspect: shownAspect,
      narrowestShown: narrowestShown ?? aspect,
      shownHint: shownHint,
      over: over,
    ),
  );
}

/// The width a banner crop is encoded at: twice a card, for dense screens.
const int _bannerOutputWidth = 1280;

class _AvatarCropSheet extends StatefulWidget {
  const _AvatarCropSheet({
    required this.title,
    required this.bytes,
    required this.circular,
    required this.aspect,
    required this.narrowestShown,
    required this.shownHint,
    this.shownAspect,
    this.over,
  });

  final String title;
  final Uint8List bytes;
  final double aspect;
  final double? shownAspect;
  final double narrowestShown;
  final String shownHint;
  final Widget? over;

  /// An avatar is drawn round; a space icon is a rounded square.
  final bool circular;

  @override
  State<_AvatarCropSheet> createState() => _AvatarCropSheetState();
}

class _AvatarCropSheetState extends State<_AvatarCropSheet> {
  final _boundary = GlobalKey();
  final _controller = TransformationController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Captures the viewport rather than reading the pan and zoom back out of
  /// the transform: what is inside the square is exactly what was shown, with
  /// no second implementation of the same geometry to disagree with it.
  ///
  /// Captured at the source picture's own resolution and minified afterwards,
  /// rather than rastered straight to [_outputEdge]. Rastering the viewport at
  /// the output size samples the decoded photo bilinearly at whatever ratio the
  /// crop happens to need - 6x for an ordinary phone picture - and throws away
  /// detail a box filter keeps. `avatar_crop_sharpness_test.dart` measures both
  /// paths against an ideal resample of the same source: capturing small landed
  /// at 86% of it, capturing large and minifying lands on it.
  ///
  /// Both buttons are disabled while this runs, so a throw anywhere in the
  /// raster-and-encode path used to leave the sheet on "Working..." with no way
  /// out. It stays open with an error instead of popping like a cancel, which
  /// left the owner on iPhone with a sheet that closed and changed nothing.
  /// A reduction that fails separately falls back to the captured bytes, which are a correct picture, just the
  /// softer one this change exists to improve on.
  Future<void> _confirm() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final object = _boundary.currentContext?.findRenderObject();
    Uint8List? out;
    if (object is RenderRepaintBoundary) {
      try {
        out = await _capture(object);
      } catch (error, stack) {
        reportFailure(LogTag.media, 'crop the avatar', error, stack);
      }
    }
    if (!mounted) return;
    if (out == null) {
      setState(() {
        _busy = false;
        _error = 'Could not crop this picture. Try another one.';
      });
      return;
    }
    dismissAppSheet(context, out);
  }

  /// Rasters [object] at [_captureEdge] and reduces it to the output size.
  Future<Uint8List?> _capture(RenderRepaintBoundary object) async {
    final banner = widget.aspect != 1;
    final captureEdge = banner ? _bannerOutputWidth * 2 : await _captureEdge();
    final image = await object.toImage(
      pixelRatio: captureEdge / object.size.width,
    );
    final ByteData? captured;
    try {
      captured = await image.toByteData(format: ui.ImageByteFormat.png);
    } finally {
      image.dispose();
    }
    final bytes = captured?.buffer.asUint8List();
    if (bytes == null || captureEdge == _outputEdge) return bytes;
    final width = banner ? _bannerOutputWidth : _outputEdge;
    final height = (width / widget.aspect).round();
    // A failed reduction still has a correct, merely softer picture in hand.
    return await minifiedPng(bytes, width: width, height: height) ?? bytes;
  }

  /// The edge to raster the viewport at: the source's own shorter side, which
  /// is what one viewport-width of it is worth at zoom 1, bounded below by the
  /// output and above by [_maxCaptureEdge].
  ///
  /// [_maxCaptureEdge] only when [sourceHeaderEdge] cannot learn the source's
  /// real size at all (a picture nothing can decode), rather than a smaller
  /// guess: capturing bigger than the source costs compute, sending
  /// [_capture] through an upscale-then-minify round trip it would not
  /// otherwise need, but capturing smaller than it costs the detail this file
  /// exists to keep, exactly as [_outputEdge] used to on every web upload.
  Future<int> _captureEdge() async {
    final shorter = await sourceHeaderEdge(widget.bytes);
    if (shorter == null) return _maxCaptureEdge;
    return shorter.clamp(_outputEdge, _maxCaptureEdge);
  }

  @override
  Widget build(BuildContext context) {
    // The viewport is square, so it has to fit the shorter side as well.
    // Sized on width alone it was 1248pt tall in a 900pt window, which pushed
    // Cancel and Use picture off the bottom of the screen on every desktop.
    final size = MediaQuery.sizeOf(context);
    final edge = widget.aspect == 1
        ? math.min(size.width - AppSpacing.s32, size.height * 0.5)
        : [
            size.width - AppSpacing.s32,
            488.0,
            size.height * 0.5 * widget.aspect,
          ].reduce(math.min);
    final viewportHeight = edge / widget.aspect;
    final shown = widget.shownAspect;
    final framed = RepaintBoundary(
      key: _boundary,
      child: SizedBox(
        width: edge,
        height: viewportHeight,
        child: InteractiveViewer(
          transformationController: _controller,
          minScale: 1,
          maxScale: 5,
          clipBehavior: Clip.hardEdge,
          child: Image.memory(
            widget.bytes,
            fit: BoxFit.cover,
            width: edge,
            height: viewportHeight,
          ),
        ),
      ),
    );
    final picture = widget.circular
        ? ClipOval(child: framed)
        : ClipRRect(
            borderRadius: BorderRadius.circular(AppRadii.card),
            child: shown == null
                ? framed
                : Stack(
                    children: [
                      framed,
                      Positioned.fill(
                        key: const Key('crop-frame'),
                        child: _Unseen(
                          strip: (viewportHeight - edge / shown) / 2,
                          side:
                              (edge - viewportHeight * widget.narrowestShown) /
                              2,
                        ),
                      ),
                      if (widget.over case final over?)
                        Positioned.fill(child: IgnorePointer(child: over)),
                    ],
                  ),
          );

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.s16,
          0,
          AppSpacing.s16,
          AppSpacing.s16,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppSheetHeader(
              widget.title,
              caption: shown == null
                  ? 'Drag to move, pinch to zoom.'
                  : 'Drag to move, pinch to zoom. ${widget.shownHint}',
              padding: EdgeInsets.zero,
            ),
            const SizedBox(height: AppSpacing.s16),
            picture,
            const SizedBox(height: AppSpacing.s16),
            if (_error != null) ...[
              AppErrorState(
                message: _error!,
                onDismiss: () => setState(() => _error = null),
              ),
              const SizedBox(height: AppSpacing.s16),
            ],
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    label: 'Cancel',
                    variant: AppButtonVariant.ghost,
                    onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  ),
                ),
                const SizedBox(width: AppSpacing.s8),
                Expanded(
                  child: AppButton(
                    label: _busy ? 'Working...' : 'Use picture',
                    variant: AppButtonVariant.primary,
                    onPressed: _busy ? null : _confirm,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Dims what is uploaded but not always drawn: a [strip] above and below the part that is, and a [side] left and right of it.
class _Unseen extends StatelessWidget {
  const _Unseen({required this.strip, required this.side});

  final double strip;
  final double side;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final inset = EdgeInsets.symmetric(vertical: strip, horizontal: side);
    return IgnorePointer(
      child: CustomPaint(
        painter: _UnseenPainter(
          inset: inset,
          colour: tokens.surfaceBase.withValues(alpha: 0.7),
        ),
        child: Padding(
          padding: inset,
          child: const SizedBox.expand(key: Key('crop-seen')),
        ),
      ),
    );
  }
}

/// One shape rather than four strips, which leave hairlines where they meet between pixels.
class _UnseenPainter extends CustomPainter {
  const _UnseenPainter({required this.inset, required this.colour});

  final EdgeInsets inset;
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    final whole = Offset.zero & size;
    canvas.drawDRRect(
      RRect.fromRectAndRadius(whole, Radius.zero),
      RRect.fromRectAndRadius(inset.deflateRect(whole), Radius.zero),
      Paint()..color = colour,
    );
  }

  @override
  bool shouldRepaint(_UnseenPainter old) =>
      old.inset != inset || old.colour != colour;
}
