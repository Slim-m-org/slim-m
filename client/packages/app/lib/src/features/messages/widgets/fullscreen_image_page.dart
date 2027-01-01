// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One image inside the fullscreen viewer: the zoom, the pan, the
/// drag-to-dismiss and the decode-failure state for a single attachment.
///
/// Split out of `fullscreen_image_viewer.dart` when that viewer became a
/// gallery. A message can carry several images, and it opened one with no way
/// to reach the rest; the page the reader is looking at is now this widget,
/// and the viewer around it owns the backdrop, the header and the paging.
///
/// It reports whether it is zoomed, because the viewer has to stop paging
/// while the reader is panning around inside one image - a horizontal drag
/// means pan then, not "next".
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/bounded_image_decode.dart';
import '../../../providers/image_header_size.dart';
import '../../../widgets/animation_gate.dart';
import '../providers/attachment_preview_bytes.dart';
import '../../../widgets/image_decode.dart';
import 'image_natural_size.dart';

/// The longest side a still decodes to on the web. A 12000 px square decoded whole draws black there, past the texture size a browser's GPU takes.
const int kWebStillMaxEdge = 4096;

/// Decode sizes go up in these steps, so a window being resized rarely decodes again.
const int kFullscreenEdgeStep = 512;

/// Screen pixels per logical one a still is decoded for at least: it is drawn
/// smaller once more after that, which would soften it at exactly the screen's.
const double _kStillMinRatio = 1.5;

/// The longest side the viewer decodes to, or null for the whole image.
///
/// A still gets the pixels of the screen, and [zoom] times as many once
/// somebody zooms in: a 48 megapixel photo decoded whole takes 192 MB. A large
/// animation decodes every frame, so it never gets more than the screen.
/// [longest] is the image's own longer side, where its header says.
/// One that is not [shrunkByDecoder] is decoded at half its size or whole:
/// the engine skips pixels past that, and thin lines and text go with them.
int? fullscreenDecodeEdge({
  required int screen,
  required bool animated,
  required bool web,
  int zoom = 1,
  int? longest,
  bool shrunkByDecoder = true,
}) {
  if (animated) return screen;
  final ceiling = web ? math.max(screen, kWebStillMaxEdge) : null;
  var wanted = screen * zoom;
  if (longest != null && !shrunkByDecoder) {
    final half = (longest / 2).ceil();
    wanted = wanted <= half ? half : longest;
  }
  if (ceiling != null) wanted = math.min(wanted, ceiling);
  // One name for the whole image, or every step past its size decodes it again.
  if (longest != null && longest <= wanted) return null;
  return wanted;
}

/// The step of [fullscreenDecodeEdge] that has a pixel for every one shown at [scale].
int fullscreenZoomStep(double scale) =>
    scale <= 2 ? 2 : math.pow(2, (math.log(scale) / math.ln2).ceil()).toInt();

/// How far past its own pixels a small image may be drawn.
const double kFullscreenMaxUpscale = 2;

/// The box [natural] is drawn in inside [available]: the whole window for a
/// big image, at most [kFullscreenMaxUpscale] times its pixels for a small one.
///
/// A preview the server shrank to one of its buckets says nothing about the
/// original's size, so only a size outside the buckets (or a known original)
/// is capped.
Size fullscreenPaintBox(
  Size natural,
  Size available, {
  required bool original,
}) {
  final shrunk = attachmentPreviewBuckets.contains(
    math.max(natural.width, natural.height).round(),
  );
  if (natural.isEmpty || (!original && shrunk)) return available;
  final scale = math.min(
    math.min(
      available.width / natural.width,
      available.height / natural.height,
    ),
    kFullscreenMaxUpscale,
  );
  return Size(natural.width * scale, natural.height * scale);
}

class FullscreenImagePage extends StatefulWidget {
  const FullscreenImagePage({
    super.key,
    required this.filename,
    required this.bytes,
    required this.onDismiss,
    required this.onZoomChanged,
    this.heroTag,
    this.isOriginal = true,
  });

  /// False while [bytes] is the inline preview, whose size is not the original's.
  final bool isOriginal;

  final String filename;
  final Uint8List bytes;
  final VoidCallback onDismiss;

  /// Told when this page zooms in or back out, so the viewer can freeze and
  /// unfreeze paging.
  final ValueChanged<bool> onZoomChanged;

  /// The thumbnail's own identity tag, or null for a page with no thumbnail
  /// to fly from; see the viewer's library doc for why never a shared id.
  final Object? heroTag;

  @override
  State<FullscreenImagePage> createState() => _FullscreenImagePageState();
}

class _FullscreenImagePageState extends State<FullscreenImagePage> {
  static const double _maxScale = 8;
  static const double _zoomedAbove = 1.01;
  static const double _dismissDistance = 96;
  static const double _dismissVelocity = 700;

  final TransformationController _transform = TransformationController();
  bool _zoomed = false;
  double _dragged = 0;

  /// How many times the screen's pixels are decoded; back to 1 with the zoom.
  int _step = 1;
  ImageProvider? _large;

  /// The most of those this device could decode; less once one failed.
  int _deepest = _maxScale.toInt();
  Object? _steppedBackFrom;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_syncZoom);
  }

  @override
  void didUpdateWidget(FullscreenImagePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes)) {
      _deepest = _maxScale.toInt();
    }
  }

  @override
  void dispose() {
    _transform.removeListener(_syncZoom);
    _transform.dispose();
    _releaseLarge(null);
    super.dispose();
  }

  /// Lets a picture decoded for a zoom go, once [next] is shown in its place.
  void _releaseLarge(ImageProvider? next) {
    if (_large != null && _large != next) unawaited(_large!.evict());
    _large = next;
  }

  void _syncZoom() {
    final scale = _transform.value.getMaxScaleOnAxis();
    final zoomed = scale > _zoomedAbove;
    final step = zoomed
        ? math.min(_deepest, math.max(_step, fullscreenZoomStep(scale)))
        : 1;
    if (step != _step) setState(() => _step = step);
    if (zoomed == _zoomed) return;
    setState(() => _zoomed = zoomed);
    widget.onZoomChanged(zoomed);
  }

  void _onDragUpdate(DragUpdateDetails details) {
    setState(() => _dragged = math.max(0, _dragged + details.delta.dy));
  }

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (_dragged >= _dismissDistance || velocity >= _dismissVelocity) {
      widget.onDismiss();
      return;
    }
    setState(() => _dragged = 0);
  }

  /// What to show where [failed] could not be decoded: a phone short of memory
  /// for a deep zoom keeps the picture it had.
  Widget _instead(BuildContext context, ImageProvider failed, Object error) {
    final first = _decodedFor(context, 1);
    final failure = FullscreenDecodeFailure(filename: widget.filename);
    // An error is reported until the picture after it has decoded.
    if (!identical(error, _steppedBackFrom)) {
      if (failed == first) return failure;
      _steppedBackFrom = error;
      WidgetsBinding.instance.addPostFrameCallback((_) => _stepBack(failed));
    }
    return Image(
      image: first,
      fit: BoxFit.contain,
      semanticLabel: widget.filename,
      errorBuilder: (_, _, _) => failure,
    );
  }

  void _stepBack(ImageProvider failed) {
    if (!mounted) return;
    var step = _step;
    while (step > 1 && _decodedFor(context, step) == failed) {
      step ~/= 2;
    }
    if (step != _step) setState(() => _step = _deepest = step);
  }

  int _screenEdge(BuildContext context, {required bool animated}) {
    final edge = decodeEdge(
      context,
      MediaQuery.sizeOf(context).longestSide,
      minRatio: animated ? 1 : _kStillMinRatio,
    );
    return (edge / kFullscreenEdgeStep).ceil() * kFullscreenEdgeStep;
  }

  ImageProvider _decoded(BuildContext context) {
    final picture = _decodedFor(context, _step);
    _releaseLarge(picture == _decodedFor(context, 1) ? null : picture);
    return picture;
  }

  ImageProvider _decodedFor(BuildContext context, int zoom) {
    final declared = declaredImageSize(widget.bytes);
    final animated = looksAnimated(widget.bytes);
    final edge = fullscreenDecodeEdge(
      screen: _screenEdge(context, animated: animated),
      animated: animated,
      shrunkByDecoder: isShrunkByDecoder(widget.bytes),
      web: kIsWeb,
      zoom: zoom,
      longest: declared == null
          ? null
          : math.max(declared.width, declared.height),
    );
    return edge == null
        ? BoundedMemoryImage(widget.bytes)
        : SizedPicture(widget.bytes, width: edge, height: edge);
  }

  Widget _maybeHero(Widget child) =>
      widget.heroTag == null ? child : Hero(tag: widget.heroTag!, child: child);

  @override
  Widget build(BuildContext context) {
    // Zoomed, a drag is this page's own pan; dismissing would steal it.
    final dismissible = !_zoomed;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onVerticalDragUpdate: dismissible ? _onDragUpdate : null,
      onVerticalDragEnd: dismissible ? _onDragEnd : null,
      child: Transform.translate(
        offset: Offset(0, _dragged),
        child: InteractiveViewer(
          transformationController: _transform,
          maxScale: _maxScale,
          child: _maybeHero(_image(context)),
        ),
      ),
    );
  }

  Widget _image(BuildContext context) {
    final provider = _decoded(context);
    return ImageNaturalSize(
      image: provider,
      builder: (context, natural, current) => LayoutBuilder(
        builder: (context, constraints) {
          final available = constraints.biggest;
          final box = natural == null
              ? available
              : fullscreenPaintBox(
                  natural,
                  available,
                  original: widget.isOriginal && current,
                );
          return Center(
            child: SizedBox.fromSize(
              size: box,
              child: AnimationGate(
                child: Image(
                  image: provider,
                  // The inline preview hands over to the original without a blank frame.
                  gaplessPlayback: true,
                  fit: BoxFit.contain,
                  semanticLabel: widget.filename,
                  // The inline thumbnail already tried and failed to decode these same bytes; see the viewer's own doc comment.
                  errorBuilder: (context, error, stackTrace) =>
                      _instead(context, provider, error),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// What renders in place of the image when the bytes fail to decode, on the
/// dark theme the fullscreen viewer always applies.
class FullscreenDecodeFailure extends StatelessWidget {
  const FullscreenDecodeFailure({super.key, required this.filename});

  final String filename;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.s24),
        child: Text(
          'Could not open $filename.',
          textAlign: TextAlign.center,
          style: AppText.body.copyWith(color: tokens.textSecondary),
        ),
      ),
    );
  }
}

/// What renders in place of a sibling image whose bytes could not be fetched.
///
/// Distinct from [FullscreenDecodeFailure] because the two are different
/// failures with different answers: bytes that will not decode are not worth
/// asking for again, but a fetch that failed is exactly the thing a retry
/// fixes. The inline thumbnail offers the same retry for the same reason.
class FullscreenLoadFailure extends StatelessWidget {
  const FullscreenLoadFailure({
    super.key,
    required this.filename,
    required this.onRetry,
  });

  final String filename;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Center(
      child: Semantics(
        button: true,
        label: 'Retry loading $filename',
        child: GestureDetector(
          onTap: onRetry,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.s24),
            child: Text(
              'Could not load $filename. Tap to retry.',
              textAlign: TextAlign.center,
              style: AppText.body.copyWith(color: tokens.textSecondary),
            ),
          ),
        ),
      ),
    );
  }
}
