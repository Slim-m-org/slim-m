// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The personal background picture: one painted layer behind the shell, and
/// the scope that lets panes above it show through.
///
/// Policy and the contrast it guarantees live in `app_background_policy.dart`.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'app_background_policy.dart';
import 'app_tokens.dart';
import 'custom_theme.dart';

/// How a picture is treated behind the panes. [dim] and [panelDim] are fades
/// toward the base surface, already clamped to what keeps text readable.
@immutable
class AppBackgroundStyle {
  const AppBackgroundStyle({
    required this.dim,
    required this.vignette,
    required this.blur,
    this.focus = centreFocus,
    this.panelDim,
    this.fade = 0,
  });

  /// [picture]'s settings with both fades raised to what keeps text under
  /// [tokens] readable over a picture of [range].
  factory AppBackgroundStyle.readable(
    AppTokens tokens,
    ThemePicture picture, [
    PictureRange range = PictureRange.worst,
  ]) {
    final panelDim = picture.panelDim;
    return AppBackgroundStyle(
      dim: effectiveBackgroundDim(tokens, picture.dim, range),
      vignette: picture.vignette,
      blur: picture.blur,
      focus: picture.focus,
      panelDim: panelDim == null
          ? null
          : effectiveBackgroundDim(tokens, panelDim, range),
      fade: picture.fade,
    );
  }

  final double dim;
  final bool vignette;

  /// 0 for sharp up to 1 for [maxBlurSigma].
  final double blur;

  /// The point of the picture, as fractions of its width and height, that a
  /// crop keeps as near the middle as the picture's edges allow.
  final Offset focus;

  /// The fade behind the channel and member lists, or null for the same as
  /// [dim].
  final double? panelDim;

  /// How far the conversation's picture has gone by the bottom of its pane:
  /// 0 is even, 1 ends on the plain surface.
  final double fade;

  /// What the one shared layer is painted at; panes that want less picture
  /// than this cover it further themselves.
  double get layerDim => math.min(dim, panelDim ?? dim);

  /// The conversation's fade at [t] of its height, 0 at the top.
  double dimAt(double t) => dim + (1 - dim) * fade * backgroundFadeAt(t);

  static const maxBlurSigma = 20.0;
  static const centreFocus = Offset(0.5, 0.5);

  @override
  bool operator ==(Object other) =>
      other is AppBackgroundStyle &&
      other.dim == dim &&
      other.vignette == vignette &&
      other.blur == blur &&
      other.focus == focus &&
      other.panelDim == panelDim &&
      other.fade == fade;

  @override
  int get hashCode => Object.hash(dim, vignette, blur, focus, panelDim, fade);
}

/// What panes add over the shared picture layer so each reaches its own fade.
@immutable
class AppBackgroundVeil {
  const AppBackgroundVeil({required this.style, required this.base});

  /// Null when [style] treats every pane alike, so that moving its fade
  /// repaints the picture alone and rebuilds no pane.
  static AppBackgroundVeil? of(AppBackgroundStyle style, Color base) =>
      style.panelDim == null && style.fade == 0
          ? null
          : AppBackgroundVeil(style: style, base: base);

  final AppBackgroundStyle style;
  final Color base;

  /// [surface] as a pane paints it to show the picture at [dim], which is
  /// never below the layer's own.
  Color colour(Color surface, double dim) {
    final layer = style.layerDim;
    final further = layer >= 1 ? 0.0 : (dim - layer) / (1 - layer);
    if (further <= 0) return surface.withValues(alpha: kBackgroundPaneAlpha);
    final alpha = kBackgroundPaneAlpha + (1 - kBackgroundPaneAlpha) * further;
    final shareOfBase = (alpha - kBackgroundPaneAlpha) / alpha;
    return Color.lerp(surface, base, shareOfBase)!.withValues(alpha: alpha);
  }

  Color panel(Color surface) => colour(surface, style.panelDim ?? style.dim);

  Color chat(Color surface, double t) => colour(surface, style.dimAt(t));

  @override
  bool operator ==(Object other) =>
      other is AppBackgroundVeil && other.style == style && other.base == base;

  @override
  int get hashCode => Object.hash(style, base);
}

/// Tells panes below it how much of their own surface to keep, or, with a
/// null [paneAlpha], that nothing shows through.
class AppBackgroundScope extends InheritedWidget {
  const AppBackgroundScope({
    super.key,
    required this.paneAlpha,
    this.veil,
    required super.child,
  });

  /// Panes' surfaces keep this much opacity over the picture.
  const AppBackgroundScope.active({super.key, this.veil, required super.child})
      : paneAlpha = kBackgroundPaneAlpha;

  final double? paneAlpha;

  /// The picture's treatment, or null to treat every pane alike.
  final AppBackgroundVeil? veil;

  static AppBackgroundScope? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppBackgroundScope>();

  static Color _plain(AppBackgroundScope? scope, Color surface) {
    final alpha = scope?.paneAlpha;
    return alpha == null ? surface : surface.withValues(alpha: alpha);
  }

  /// The veil in force here, or null when panes are opaque or all alike.
  static AppBackgroundVeil? veilOf(BuildContext context) {
    final scope = _of(context);
    return scope?.paneAlpha == null ? null : scope!.veil;
  }

  /// [surface] as the top of the conversation paints it: translucent over a
  /// picture, untouched otherwise.
  static Color paneColor(BuildContext context, Color surface) =>
      veilOf(context)?.chat(surface, 0) ?? _plain(_of(context), surface);

  /// [surface] as the channel and member lists paint it.
  static Color panelColor(BuildContext context, Color surface) =>
      veilOf(context)?.panel(surface) ?? _plain(_of(context), surface);

  /// Whether a picture is behind the panes here.
  static bool showingOf(BuildContext context) =>
      _of(context)?.paneAlpha != null;

  @override
  bool updateShouldNotify(AppBackgroundScope old) =>
      old.paneAlpha != paneAlpha || old.veil != veil;
}

/// Fills its box with [color] the way a pane paints it: translucent over a
/// background picture, plain otherwise.
///
/// The fill is a layer of its own under [child], so scrolling the child never
/// paints it again, and the tree is the same whatever the fill is.
///
/// Never one inside another: each keeps half of its own colour, so two hide
/// most of the picture and leave a step wherever only one of them reaches.
class PaneSurface extends StatelessWidget {
  const PaneSurface({
    super.key,
    required this.color,
    this.opaque = false,
    required this.child,
  });

  final Color color;

  /// Paints [color] plain whatever is behind, for a pane whose content does.
  final bool opaque;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final veil = opaque ? null : AppBackgroundScope.veilOf(context);
    return Stack(
      fit: StackFit.passthrough,
      children: [
        Positioned.fill(
          child: RepaintBoundary(
            child: veil == null || veil.style.fade == 0
                ? ColoredBox(
                    color: opaque
                        ? color
                        : AppBackgroundScope.paneColor(context, color),
                  )
                : CustomPaint(
                    painter: AppBackgroundFadePainter(veil: veil, color: color),
                    size: Size.infinite,
                  ),
          ),
        ),
        child,
      ],
    );
  }
}

/// Fills a pane so the picture under it grows quieter toward the bottom.
class AppBackgroundFadePainter extends CustomPainter {
  const AppBackgroundFadePainter({required this.veil, required this.color});

  final AppBackgroundVeil veil;
  final Color color;

  /// Enough straight pieces that the curve has no visible corner.
  static const _steps = 24;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final stops = [for (var i = 0; i <= _steps; i++) i / _steps];
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset.zero,
          Offset(0, size.height),
          [for (final t in stops) veil.chat(color, t)],
          stops,
        ),
    );
  }

  @override
  bool shouldRepaint(AppBackgroundFadePainter old) =>
      old.veil != veil || old.color != color;
}

/// Makes everything below opaque again: a drawer, sheet or menu that sits in
/// the shell's tree but floats over the panes.
class OpaquePanes extends StatelessWidget {
  const OpaquePanes({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => AppBackgroundScope.showingOf(context)
      ? AppBackgroundScope(paneAlpha: null, child: child)
      : child;
}

/// Paints [image] covering its box, faded toward [base], as a single layer
/// that repaints only when the picture or its style changes.
class AppBackgroundLayer extends StatelessWidget {
  const AppBackgroundLayer({
    super.key,
    required this.image,
    required this.style,
    required this.base,
  });

  final ui.Image image;
  final AppBackgroundStyle style;
  final Color base;

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: ExcludeSemantics(
          child: RepaintBoundary(
            child: CustomPaint(
              key: const Key('app_background_layer'),
              painter:
                  AppBackgroundPainter(image: image, style: style, base: base),
              size: Size.infinite,
            ),
          ),
        ),
      );
}

class AppBackgroundPainter extends CustomPainter {
  const AppBackgroundPainter({
    required this.image,
    required this.style,
    required this.base,
  });

  final ui.Image image;
  final AppBackgroundStyle style;
  final Color base;

  static const _vignetteStart = 0.4;
  static const _vignetteStrength = 0.85;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    canvas.save();
    canvas.clipRect(bounds);
    _picture(canvas, size);
    canvas.drawRect(
      bounds,
      Paint()..color = base.withValues(alpha: style.layerDim),
    );
    if (style.vignette) _vignette(canvas, size, bounds);
    canvas.restore();
  }

  void _picture(Canvas canvas, Size size) {
    final source = coverSource(
      Size(image.width.toDouble(), image.height.toDouble()),
      size,
      style.focus,
    );
    final paint = Paint()..filterQuality = FilterQuality.medium;
    final sigma = style.blur * AppBackgroundStyle.maxBlurSigma;
    if (sigma > 0) {
      paint.imageFilter = ui.ImageFilter.blur(
        sigmaX: sigma,
        sigmaY: sigma,
        tileMode: TileMode.clamp,
      );
    }
    canvas.drawImageRect(image, source, Offset.zero & size, paint);
  }

  /// The part of [picture] that fills [box] without stretching, placed around
  /// [focus] and never past the picture's edge.
  static Rect coverSource(Size picture, Size box, Offset focus) {
    final scale =
        math.max(box.width / picture.width, box.height / picture.height);
    final crop = box / scale;
    double start(double whole, double part, double at) =>
        (whole * at - part / 2).clamp(0.0, math.max(0.0, whole - part));
    return Offset(
          start(picture.width, crop.width, focus.dx),
          start(picture.height, crop.height, focus.dy),
        ) &
        crop;
  }

  void _vignette(Canvas canvas, Size size, Rect bounds) {
    final reach =
        math.sqrt(size.width * size.width + size.height * size.height);
    final shader = ui.Gradient.radial(
      bounds.center,
      reach / 2,
      [
        base.withValues(alpha: 0),
        base.withValues(alpha: _vignetteStrength),
      ],
      [_vignetteStart, 1],
    );
    canvas.drawRect(bounds, Paint()..shader = shader);
  }

  @override
  bool shouldRepaint(AppBackgroundPainter old) =>
      old.image != image || old.style != style || old.base != base;
}
