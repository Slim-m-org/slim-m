// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A slider's title over the empty upper half of the slider's own box, so the
/// pair is shorter than a column of the two and the slider keeps its whole
/// press area. The title may take any number of lines.
library;

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

enum TitleOverSliderSlot { title, slider }

class TitleOverSlider
    extends
        SlottedMultiChildRenderObjectWidget<TitleOverSliderSlot, RenderBox> {
  const TitleOverSlider({
    super.key,
    required this.title,
    required this.slider,
    required this.clearance,
  });

  final Widget title;
  final Widget slider;

  /// The least distance from the title's foot down to the slider's middle.
  final double clearance;

  @override
  Iterable<TitleOverSliderSlot> get slots => TitleOverSliderSlot.values;

  @override
  Widget childForSlot(TitleOverSliderSlot slot) => switch (slot) {
    TitleOverSliderSlot.title => title,
    TitleOverSliderSlot.slider => slider,
  };

  @override
  RenderTitleOverSlider createRenderObject(BuildContext context) =>
      RenderTitleOverSlider(clearance);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderTitleOverSlider renderObject,
  ) => renderObject.clearance = clearance;
}

class RenderTitleOverSlider extends RenderBox
    with SlottedContainerRenderObjectMixin<TitleOverSliderSlot, RenderBox> {
  RenderTitleOverSlider(this._clearance);

  double _clearance;

  set clearance(double value) {
    if (value == _clearance) return;
    _clearance = value;
    markNeedsLayout();
  }

  RenderBox get _title => childForSlot(TitleOverSliderSlot.title)!;
  RenderBox get _slider => childForSlot(TitleOverSliderSlot.slider)!;

  /// The title first, for reading order; the slider is painted and hit over it.
  @override
  Iterable<RenderBox> get children => [
    ?childForSlot(TitleOverSliderSlot.title),
    ?childForSlot(TitleOverSliderSlot.slider),
  ];

  double _drop(double title, double slider) =>
      math.max(0, title + _clearance - slider / 2);

  @override
  double computeMinIntrinsicWidth(double height) => math.max(
    _title.getMinIntrinsicWidth(height),
    _slider.getMinIntrinsicWidth(height),
  );

  @override
  double computeMaxIntrinsicWidth(double height) => math.max(
    _title.getMaxIntrinsicWidth(height),
    _slider.getMaxIntrinsicWidth(height),
  );

  @override
  double computeMinIntrinsicHeight(double width) =>
      computeMaxIntrinsicHeight(width);

  @override
  double computeMaxIntrinsicHeight(double width) {
    final slider = _slider.getMaxIntrinsicHeight(width);
    return slider + _drop(_title.getMaxIntrinsicHeight(width), slider);
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final inner = BoxConstraints.tightFor(width: constraints.maxWidth);
    final title = _title.getDryLayout(inner);
    final slider = _slider.getDryLayout(inner);
    return constraints.constrain(
      Size(
        constraints.maxWidth,
        slider.height + _drop(title.height, slider.height),
      ),
    );
  }

  @override
  void performLayout() {
    final inner = BoxConstraints.tightFor(width: constraints.maxWidth);
    _title.layout(inner, parentUsesSize: true);
    _slider.layout(inner, parentUsesSize: true);
    final drop = _drop(_title.size.height, _slider.size.height);
    (_title.parentData! as BoxParentData).offset = Offset.zero;
    (_slider.parentData! as BoxParentData).offset = Offset(0, drop);
    size = constraints.constrain(
      Size(constraints.maxWidth, _slider.size.height + drop),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    for (final child in children) {
      context.paintChild(
        child,
        offset + (child.parentData! as BoxParentData).offset,
      );
    }
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintOffset(
        offset: (_slider.parentData! as BoxParentData).offset,
        position: position,
        hitTest: (result, at) => _slider.hitTest(result, position: at),
      );
}
