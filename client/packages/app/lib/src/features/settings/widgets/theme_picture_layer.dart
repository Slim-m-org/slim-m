// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A theme's ground as the app paints it: its base colour and, over it, its
/// picture with the same fade, blur and vignette, at any size.
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/bounded_image_decode.dart';
import '../providers/theme_pictures.dart';

class ThemeGround extends StatelessWidget {
  const ThemeGround({
    super.key,
    required this.tokens,
    this.picture,
    this.treatment,
    required this.child,
  });

  final AppTokens tokens;

  /// Null paints the plain base colour under opaque panes.
  final ThemePictureData? picture;
  final ThemePicture? treatment;

  /// The app over it; its panes show the picture through as in the app.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final data = picture;
    final treated = treatment;
    final style = data == null || treated == null
        ? null
        : AppBackgroundStyle.readable(tokens, treated, data.range);
    // A blur is meant for the whole window, so a small drawing gets less of it.
    final window = MediaQuery.sizeOf(context).width;
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: tokens.surfaceBase),
        if (style != null)
          LayoutBuilder(
            builder: (context, box) {
              return _PaintedPicture(
                data: data!,
                width: box.maxWidth,
                base: tokens.surfaceBase,
                style: AppBackgroundStyle(
                  dim: style.dim,
                  vignette: style.vignette,
                  blur: style.blur * box.maxWidth / window,
                  focus: style.focus,
                  panelDim: style.panelDim,
                  fade: style.fade,
                ),
              );
            },
          ),
        AppBackgroundScope(
          paneAlpha: style == null ? null : kBackgroundPaneAlpha,
          veil: style == null
              ? null
              : AppBackgroundVeil.of(style, tokens.surfaceBase),
          child: child,
        ),
        if (tokens.backdrop == AppBackdrop.halloweenWebs)
          const IgnorePointer(
            child: CustomPaint(painter: HalloweenWebsPainter()),
          ),
      ],
    );
  }
}

/// The app's own background painter over a picture decoded near [width].
class _PaintedPicture extends StatefulWidget {
  const _PaintedPicture({
    required this.data,
    required this.width,
    required this.base,
    required this.style,
  });

  final ThemePictureData data;
  final double width;
  final Color base;
  final AppBackgroundStyle style;

  @override
  State<_PaintedPicture> createState() => _PaintedPictureState();
}

class _PaintedPictureState extends State<_PaintedPicture> {
  /// Decode widths go up in these steps, so a resize rarely decodes again.
  static const _step = 240;

  ImageStream? _stream;
  ImageInfo? _shown;
  late final _listener = ImageStreamListener(_take, onError: (_, _) {});

  void _take(ImageInfo info, bool _) {
    final old = _shown;
    setState(() => _shown = info);
    old?.dispose();
  }

  void _resolve() {
    final pixels = widget.width * MediaQuery.devicePixelRatioOf(context);
    final steps = (pixels / _step).ceil().clamp(1, 100);
    final ThemePictureData(:bytes, :name) = widget.data;
    final next = ResizeImage(
      name == null ? BoundedMemoryImage(bytes) : NamedMemoryImage(name, bytes),
      width: steps * _step,
      policy: ResizeImagePolicy.fit,
    ).resolve(createLocalImageConfiguration(context));
    if (next.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = next..addListener(_listener);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(_PaintedPicture old) {
    super.didUpdateWidget(old);
    if (old.width != widget.width ||
        !identical(old.data.bytes, widget.data.bytes)) {
      _resolve();
    }
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    _shown?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ui.Image? image = _shown?.image;
    return image == null
        ? const SizedBox.shrink()
        : AppBackgroundLayer(
            image: image,
            base: widget.base,
            style: widget.style,
          );
  }
}
