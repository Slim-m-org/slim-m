// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A card block laid out at what it draws, while its finger targets keep their
/// full size and reach into the gaps above and below.
library;

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Takes [above] and [below] off the height [child] lays out at, and leaves
/// [gap] under what remains. Presses in the parts taken off still land.
///
/// Every render box checks its own bounds before asking its children, so this
/// has to be the outermost render object of its block, directly in the card's
/// column.
class MemberCardReachBlock extends SingleChildRenderObjectWidget {
  const MemberCardReachBlock({
    super.key,
    this.above = 0,
    this.below = 0,
    this.gap = 0,
    required Widget super.child,
  });

  final double above;
  final double below;
  final double gap;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderReachBlock(above, below, gap);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderShiftedBox renderObject,
  ) => (renderObject as _RenderReachBlock).update(above, below, gap);
}

class _RenderReachBlock extends RenderShiftedBox {
  _RenderReachBlock(this._above, this._below, this._gap) : super(null);

  double _above;
  double _below;
  double _gap;

  void update(double above, double below, double gap) {
    if (above == _above && below == _below && gap == _gap) return;
    _above = above;
    _below = below;
    _gap = gap;
    markNeedsLayout();
  }

  Size _sizeFor(BoxConstraints constraints, Size child) =>
      constraints.constrain(
        Size(child.width, math.max(0.0, child.height - _above - _below) + _gap),
      );

  BoxConstraints _loose(BoxConstraints constraints) =>
      constraints.copyWith(minHeight: 0, maxHeight: double.infinity);

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _sizeFor(constraints, child!.getDryLayout(_loose(constraints)));

  @override
  void performLayout() {
    final child = this.child!;
    child.layout(_loose(constraints), parentUsesSize: true);
    (child.parentData! as BoxParentData).offset = Offset(0, -_above);
    size = _sizeFor(constraints, child.size);
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final reach = Rect.fromLTRB(0, -_above, size.width, size.height + _below);
    if (!reach.contains(position)) return false;
    if (!hitTestChildren(result, position: position)) return false;
    result.add(BoxHitTestEntry(this, position));
    return true;
  }
}
