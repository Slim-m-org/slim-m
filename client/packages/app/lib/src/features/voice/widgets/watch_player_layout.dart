// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Lays a movie player out on one line: transport, film, choices.
///
/// Where the film would get less than [WatchPlayerLayout.minFilmWidth] it takes
/// its own line and the two chip groups share the one under it, or wrap when
/// even that is too narrow. A render object rather than a [LayoutBuilder]
/// because the dock card sizes itself by intrinsics.
library;

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

class WatchPlayerLayout extends MultiChildRenderObjectWidget {
  WatchPlayerLayout({
    super.key,
    required Widget transport,
    required Widget film,
    required Widget choices,
  }) : super(children: [transport, film, choices]);

  /// Narrowest the film's column gets beside the chips: two times and a bar worth dragging.
  static const double minFilmWidth = 260;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderWatchPlayer();
}

class _RenderWatchPlayer extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, MultiChildLayoutParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, MultiChildLayoutParentData> {
  static const double _gap = AppSpacing.s8;

  RenderBox get _transport => firstChild!;
  RenderBox get _film => childAfter(_transport)!;
  RenderBox get _choices => lastChild!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! MultiChildLayoutParentData) {
      child.parentData = MultiChildLayoutParentData();
    }
  }

  Size _layout(BoxConstraints constraints, {required bool dry}) {
    final width = constraints.maxWidth;
    Size measure(RenderBox child, BoxConstraints c) {
      if (dry) return child.getDryLayout(c);
      child.layout(c, parentUsesSize: true);
      return child.size;
    }

    void place(RenderBox child, double x, double y) {
      if (dry) return;
      (child.parentData! as MultiChildLayoutParentData).offset = Offset(x, y);
    }

    final t = measure(_transport, BoxConstraints(maxWidth: width));
    final c = measure(_choices, BoxConstraints(maxWidth: width));
    final beside = width - t.width - c.width - 2 * _gap;
    if (beside >= WatchPlayerLayout.minFilmWidth) {
      final f = measure(_film, BoxConstraints.tightFor(width: beside));
      final height = [t.height, f.height, c.height].reduce(math.max);
      place(_transport, 0, (height - t.height) / 2);
      place(_film, t.width + _gap, (height - f.height) / 2);
      place(_choices, width - c.width, (height - c.height) / 2);
      return constraints.constrain(Size(width, height));
    }
    final f = measure(_film, BoxConstraints.tightFor(width: width));
    place(_film, 0, 0);
    place(_transport, 0, f.height);
    if (t.width + c.width <= width) {
      place(_choices, width - c.width, f.height);
      final height = f.height + math.max(t.height, c.height);
      return constraints.constrain(Size(width, height));
    }
    place(_choices, 0, f.height + t.height);
    return constraints.constrain(Size(width, f.height + t.height + c.height));
  }

  @override
  void performLayout() => size = _layout(constraints, dry: false);

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _layout(constraints, dry: true);

  @override
  double computeMinIntrinsicWidth(double height) => [
    _transport.getMinIntrinsicWidth(height),
    _film.getMinIntrinsicWidth(height),
    _choices.getMinIntrinsicWidth(height),
  ].reduce(math.max);

  @override
  double computeMaxIntrinsicWidth(double height) =>
      _transport.getMaxIntrinsicWidth(height) +
      math.max(
        WatchPlayerLayout.minFilmWidth,
        _film.getMaxIntrinsicWidth(height),
      ) +
      _choices.getMaxIntrinsicWidth(height) +
      2 * _gap;

  @override
  double computeMinIntrinsicHeight(double width) => _layout(
    BoxConstraints(maxWidth: width.isFinite ? width : getMaxIntrinsicWidth(0)),
    dry: true,
  ).height;

  @override
  double computeMaxIntrinsicHeight(double width) =>
      computeMinIntrinsicHeight(width);

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
