// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// An image, or a flat disc, shaped as a rounded rect (a circle when the
/// radius is half the size). A disc bakes the shape into a bitmap at three
/// pixels per logical pixel or the display's own density, whichever is higher,
/// and draws that bitmap scaled down.
///
/// The Linux desktop renders with Impeller on OpenGL, which anti-aliases a
/// clip or a shape fill only partly: measured on the owner's renderer, a
/// 32px clipped circle had about 60 blended edge pixels, against about 110
/// for this supersampled bake, close to a true anti-aliased edge. The bake is
/// what makes an avatar a smooth circle on a 1x display. A denser display
/// already has the pixels, so it does not bake more than its own density.
///
/// Drawing a picture through that bake left it soft, so a picture shows it only
/// until [resampleShaped] has made one of exactly the painted pixels, drawn
/// one to one. That one is kept in the picture cache, so a picture scrolled
/// back to is sharp at once. An animation stays with the bake. Scaled by
/// something above it, the sharp one is filtered.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'avatar_resample.dart';

/// The fewest pixels per logical pixel a shape is baked at.
const double kShapeBakeDensity = 3;

/// Largest bake edge, so a huge avatar does not allocate a huge texture.
const int _maxBake = 1024;

int _bakeEdge(double size, double devicePixelRatio) => math.min(
      _maxBake,
      (size * math.max(devicePixelRatio, kShapeBakeDensity)).ceil(),
    );

/// [source] cropped to a centred square, shaped, at [edge] pixels.
ui.Image _bake(ui.Image source, int edge, double radiusFraction) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final side = edge.toDouble();
  final square = math.min(source.width, source.height).toDouble();
  final crop = Rect.fromCenter(
    center: Offset(source.width / 2, source.height / 2),
    width: square,
    height: square,
  );
  canvas.clipRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(0, 0, side, side),
      Radius.circular(side * radiusFraction),
    ),
  );
  canvas.drawImageRect(
    source,
    crop,
    Rect.fromLTWH(0, 0, side, side),
    Paint()..filterQuality = FilterQuality.medium,
  );
  return _imageOf(recorder, edge);
}

/// The recording as an image; the picture is disposed, since the image keeps what it needs of it.
ui.Image _imageOf(ui.PictureRecorder recorder, int edge) {
  final picture = recorder.endRecording();
  try {
    return picture.toImageSync(edge, edge);
  } finally {
    picture.dispose();
  }
}

final Map<(int, int), ui.Image> _discMasks = {};

/// Streams seen to move. A frame of one must not be kept as its picture.
final Expando<bool> _animated = Expando<bool>();

/// A white shape at [edge] pixels, shared by every flat disc of that size.
ui.Image _discMask(int edge, double radiusFraction) {
  final key = (edge, (radiusFraction * 1000).round());
  return _discMasks.putIfAbsent(key, () {
    final recorder = ui.PictureRecorder();
    final side = edge.toDouble();
    Canvas(recorder).drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(0, 0, side, side),
        Radius.circular(side * radiusFraction),
      ),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    return _imageOf(recorder, edge);
  });
}

void _drawScaled(Canvas canvas, Size size, ui.Image image, Paint paint) {
  canvas.drawImageRect(
    image,
    Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    Offset.zero & size,
    paint,
  );
}

/// A flat [color] disc (or rounded square) with a supersampled edge.
class AppShapedDisc extends StatelessWidget {
  const AppShapedDisc({
    super.key,
    required this.color,
    required this.size,
    required this.radius,
    this.child,
  });

  final Color color;
  final double size;
  final double radius;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final edge = _bakeEdge(size, MediaQuery.devicePixelRatioOf(context));
    return CustomPaint(
      size: Size.square(size),
      painter: _DiscPainter(_discMask(edge, radius / size), color),
      child: SizedBox.square(dimension: size, child: child),
    );
  }
}

class _DiscPainter extends CustomPainter {
  _DiscPainter(this.mask, this.color);

  final ui.Image mask;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) => _drawScaled(
        canvas,
        size,
        mask,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..colorFilter = ColorFilter.mode(color, BlendMode.srcIn),
      );

  @override
  bool shouldRepaint(_DiscPainter oldDelegate) =>
      oldDelegate.mask != mask || oldDelegate.color != color;
}

class AppShapedImage extends StatefulWidget {
  const AppShapedImage({
    super.key,
    required this.image,
    required this.size,
    required this.radius,
    required this.errorBuilder,
    this.filterQuality = FilterQuality.medium,
  });

  final ImageProvider image;
  final double size;
  final double radius;

  /// Drawn when the image cannot be loaded.
  final WidgetBuilder errorBuilder;

  /// Medium, not high: measured on Skia, high aliased a minified photo worse.
  final FilterQuality filterQuality;

  @override
  State<AppShapedImage> createState() => _AppShapedImageState();
}

class _AppShapedImageState extends State<AppShapedImage> {
  ImageStream? _stream;
  ImageInfo? _info;
  ui.Image? _baked;
  bool _failed = false;

  /// The picture at exactly the painted pixels, once it is made.
  ImageInfo? _sharp;
  ImageStream? _sharpStream;
  Object? _sharpKey;
  int _frames = 0;
  late final _listener = ImageStreamListener(_onImage, onError: _onError);
  late final _sharpListener =
      ImageStreamListener(_onSharp, onError: (_, __) {});

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
    _sharpen();
    _rebake();
  }

  @override
  void didUpdateWidget(AppShapedImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.image != widget.image || oldWidget.size != widget.size) {
      _resolve();
    }
    if (oldWidget.radius != widget.radius || oldWidget.size != widget.size) {
      _sharpen();
      _rebake();
    }
  }

  void _resolve() {
    final stream = widget.image.resolve(
      createLocalImageConfiguration(context, size: Size.square(widget.size)),
    );
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _dropPrevious();
    _stream = stream;
    stream.addListener(_listener);
  }

  /// A new provider must not paint the last one's picture while it loads.
  void _dropPrevious() {
    _info?.dispose();
    _info = null;
    _baked?.dispose();
    _baked = null;
    _failed = false;
    _dropSharp();
    _frames = 0;
  }

  void _rebake() {
    final info = _info;
    if (info == null || _sharp != null) return;
    final edge = _bakeEdge(
      widget.size,
      MediaQuery.devicePixelRatioOf(context),
    );
    _baked?.dispose();
    _baked = _bake(info.image, edge, widget.radius / widget.size);
  }

  void _onImage(ImageInfo info, bool synchronousCall) {
    setState(() {
      _info?.dispose();
      _info = info;
      _failed = false;
      if (++_frames == 1) {
        _sharpen();
      } else {
        _forgetSharp();
      }
      _rebake();
    });
  }

  void _sharpen() {
    final info = _info;
    if (info == null || _frames > 1) return;
    if (_animated[_stream!.completer!] ?? false) return;
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final edge = math.min(_maxBake, (widget.size * ratio).round());
    final radius = widget.radius / widget.size;
    final key = (_stream!.key, edge, (radius * 1000).round());
    if (key == _sharpKey) return;
    _dropSharp();
    _sharpKey = key;
    final completer = PaintingBinding.instance.imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(
        resampleShaped(info.image.clone(), edge, radius)
            .then((image) => ImageInfo(image: image)),
      ),
      // Without pixels to read, the bake stays.
      onError: (_, __) {},
    );
    if (completer == null) return;
    _sharpStream = _CompleterStream(completer)..addListener(_sharpListener);
  }

  void _onSharp(ImageInfo info, bool synchronousCall) {
    setState(() {
      _sharp?.dispose();
      _sharp = info;
      _baked?.dispose();
      _baked = null;
    });
  }

  void _forgetSharp() {
    if (_stream?.completer case final completer?) _animated[completer] = true;
    final key = _sharpKey;
    _dropSharp();
    if (key != null) PaintingBinding.instance.imageCache.evict(key);
  }

  void _dropSharp() {
    _sharpStream?.removeListener(_sharpListener);
    _sharpStream = null;
    _sharp?.dispose();
    _sharp = null;
    _sharpKey = null;
  }

  void _onError(Object error, StackTrace? stack) {
    setState(() => _failed = true);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _info?.dispose();
    _baked?.dispose();
    _dropSharp();
    super.dispose();
  }

  Widget _sharpPaint(ui.Image image) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    final viewRatio = View.of(context).devicePixelRatio;
    return Builder(
      // Its render object is the CustomPaint's, whose transform the painter reads.
      builder: (box) => CustomPaint(
        painter: _SharpPainter(image, ratio, viewRatio, box),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return widget.errorBuilder(context);
    return SizedBox.square(
      dimension: widget.size,
      child: switch ((_sharp, _baked)) {
        (final sharp?, _) => _sharpPaint(sharp.image),
        (_, final baked?) => CustomPaint(
            painter: _ImagePainter(baked, widget.filterQuality),
          ),
        _ => null,
      },
    );
  }
}

class _ImagePainter extends CustomPainter {
  _ImagePainter(this.image, this.filterQuality);

  final ui.Image image;
  final FilterQuality filterQuality;

  @override
  void paint(Canvas canvas, Size size) =>
      _drawScaled(canvas, size, image, Paint()..filterQuality = filterQuality);

  @override
  bool shouldRepaint(_ImagePainter oldDelegate) =>
      oldDelegate.image != image || oldDelegate.filterQuality != filterQuality;
}

class _CompleterStream extends ImageStream {
  _CompleterStream(ImageStreamCompleter completer) {
    setCompleter(completer);
  }
}

/// One image pixel to one screen pixel. Nearest, because a picture at a
/// fraction of a pixel, as a scrolled one is, would be blurred by any other.
/// Scaled by something above, such as a call tile fitting its card, nearest
/// would drop whole rows, so that is filtered.
class _SharpPainter extends CustomPainter {
  _SharpPainter(this.image, this.devicePixelRatio, this.viewRatio, this.box);

  final ui.Image image;
  final double devicePixelRatio;
  final double viewRatio;
  final BuildContext box;

  bool get _oneToOne {
    final m = box.findRenderObject()!.getTransformTo(null).storage;
    bool unscaled(double x, double y) =>
        (math.sqrt(x * x + y * y) * viewRatio / devicePixelRatio - 1).abs() <
        0.001;
    return unscaled(m[0], m[1]) && unscaled(m[4], m[5]);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final side = image.width / devicePixelRatio;
    final inset = (size.width - side) / 2;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(inset, inset, side, side),
      Paint()
        ..filterQuality = _oneToOne ? FilterQuality.none : FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_SharpPainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.devicePixelRatio != devicePixelRatio ||
      oldDelegate.viewRatio != viewRatio;
}
