// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Clips a child taller than [BoundedFadeBox.maxHeight] and fades its last lines into [BoundedFadeBox.fadeColor].
library;

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Lets its child lay out at full height, then shows no more than [maxHeight] of it.
class BoundedFadeBox extends SingleChildRenderObjectWidget {
  const BoundedFadeBox({
    super.key,
    required this.maxHeight,
    this.fadeHeight = 32,
    super.child,
  });

  final double maxHeight;

  final double fadeHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBoundedFade(maxHeight: maxHeight, fadeHeight: fadeHeight);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RenderBoundedFade)
      ..maxHeight = maxHeight
      ..fadeHeight = fadeHeight;
  }
}

class _RenderBoundedFade extends RenderShiftedBox {
  _RenderBoundedFade({required double maxHeight, required double fadeHeight})
    : _maxHeight = maxHeight,
      _fadeHeight = fadeHeight,
      super(null);

  double _maxHeight;
  double _fadeHeight;
  bool _overflows = false;

  set maxHeight(double value) {
    if (value == _maxHeight) return;
    _maxHeight = value;
    markNeedsLayout();
  }

  set fadeHeight(double value) {
    if (value == _fadeHeight) return;
    _fadeHeight = value;
    markNeedsPaint();
  }

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(
      constraints.copyWith(minHeight: 0, maxHeight: double.infinity),
      parentUsesSize: true,
    );
    _overflows = child.size.height > _maxHeight;
    size = constraints.constrain(
      Size(child.size.width, math.min(child.size.height, _maxHeight)),
    );
  }

  @override
  ShaderMaskLayer? get layer => super.layer as ShaderMaskLayer?;

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null || !_overflows) {
      layer = null;
      if (child != null) context.paintChild(child, offset);
      return;
    }
    // The text itself fades: a colour laid over it would show on a picture.
    layer ??= ShaderMaskLayer();
    layer!
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: const [Color(0xFF000000), Color(0x00000000)],
        stops: [math.max(0, 1 - _fadeHeight / size.height), 1],
      ).createShader(Offset.zero & size)
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(layer!, (context, offset) {
      context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        (context, offset) => context.paintChild(child, offset),
      );
    }, offset);
  }
}
