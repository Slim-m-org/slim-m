// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A slider's title over the empty upper part of the slider's own box, so the
/// pair is shorter than a column of the two and the slider keeps its whole
/// press area. The title sits just above the track and may take any number of
/// lines.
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
    this.trackDrop = 0,
  });

  final Widget title;
  final Widget slider;

  /// The least distance from the title's foot down to the slider's middle.
  final double clearance;

  /// The slider's own [AppSlider.trackDrop].
  final double trackDrop;

  @override
  Iterable<TitleOverSliderSlot> get slots => TitleOverSliderSlot.values;

  @override
  Widget childForSlot(TitleOverSliderSlot slot) => switch (slot) {
    TitleOverSliderSlot.title => title,
    TitleOverSliderSlot.slider => slider,
  };

  @override
  RenderTitleOverSlider createRenderObject(BuildContext context) =>
      RenderTitleOverSlider(clearance, trackDrop);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderTitleOverSlider renderObject,
  ) => renderObject
    ..clearance = clearance
    ..trackDrop = trackDrop;
}

class RenderTitleOverSlider extends RenderBox
    with SlottedContainerRenderObjectMixin<TitleOverSliderSlot, RenderBox> {
  RenderTitleOverSlider(this._clearance, this._trackDrop);

  double _clearance;
  double _trackDrop;

  set trackDrop(double value) {
    if (value == _trackDrop) return;
    _trackDrop = value;
    markNeedsLayout();
  }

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

  /// Where the title's top and the slider's top go, for their two heights.
  ({double title, double slider}) _tops(double title, double slider) {
    final top = slider / 2 + _trackDrop - _clearance - title;
    return (title: math.max(0, top), slider: math.max(0, -top));
  }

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
    return slider + _tops(_title.getMaxIntrinsicHeight(width), slider).slider;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final inner = BoxConstraints.tightFor(width: constraints.maxWidth);
    final title = _title.getDryLayout(inner);
    final slider = _slider.getDryLayout(inner);
    return constraints.constrain(
      Size(
        constraints.maxWidth,
        slider.height + _tops(title.height, slider.height).slider,
      ),
    );
  }

  @override
  void performLayout() {
    final inner = BoxConstraints.tightFor(width: constraints.maxWidth);
    _title.layout(inner, parentUsesSize: true);
    _slider.layout(inner, parentUsesSize: true);
    final tops = _tops(_title.size.height, _slider.size.height);
    (_title.parentData! as BoxParentData).offset = Offset(0, tops.title);
    (_slider.parentData! as BoxParentData).offset = Offset(0, tops.slider);
    size = constraints.constrain(
      Size(constraints.maxWidth, _slider.size.height + tops.slider),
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
