// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The transcript's list, which keeps a scrolled-up reader's place.
///
/// A reversed list measures from the newest row, so anything that arrives,
/// grows or leaves below the reader would move what they are reading. This
/// sliver remembers where the rows on screen stood and lays the others out
/// around them, moving the scroll offset by exactly what changed below.
/// At the newest message it does nothing, so the list follows.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

class TranscriptList extends ListView {
  const TranscriptList({
    super.key,
    super.controller,
    super.reverse,
    super.shrinkWrap,
    super.padding,
    super.semanticChildCount,
    required super.childrenDelegate,
  }) : super.custom();

  @override
  Widget buildChildLayout(BuildContext context) =>
      _HeldSliverList(delegate: childrenDelegate);
}

class _HeldSliverList extends SliverList {
  const _HeldSliverList({required super.delegate});

  @override
  RenderSliverList createRenderObject(BuildContext context) =>
      _RenderHeldSliverList(
        childManager: context as SliverMultiBoxAdaptorElement,
      );
}

/// Where a row's top edge stood, in the list's own scroll coordinates.
class _Held {
  _Held(this.row, this.top);

  final RenderBox row;
  double top;
}

class _RenderHeldSliverList extends RenderSliverList {
  _RenderHeldSliverList({required super.childManager});

  /// Within this of the newest end the reader is following, not reading back.
  static const double _followingSlop = 4;

  /// Rows on screen after the last layout, best anchor first.
  List<_Held> _held = const [];

  @override
  void performLayout() {
    if (constraints.scrollOffset <= _followingSlop) {
      _restartIfAway();
      super.performLayout();
      _remember();
      return;
    }
    final anchor = _held.where((h) => h.row.parent == this).firstOrNull;
    if (anchor != null) {
      final correction = _layOutBelow(anchor);
      if (correction != 0) {
        geometry = SliverGeometry(scrollOffsetCorrection: correction);
        return;
      }
    }
    super.performLayout();
    final rebased = geometry!.scrollOffsetCorrection;
    if (rebased != null) {
      for (final held in _held) {
        held.top += rebased;
      }
      return;
    }
    // A row inserted between two built ones is only measured by the pass above.
    final moved = anchor == null || anchor.row.parent != this
        ? 0.0
        : _topOf(anchor.row) - anchor.top;
    if (moved.abs() > precisionErrorTolerance) {
      anchor!.top += moved;
      geometry = SliverGeometry(scrollOffsetCorrection: moved);
      return;
    }
    _remember();
  }

  /// Arrivals held back above left the offsets short of the newest rows, so
  /// a jump down to them lays the list out again from the first one.
  void _restartIfAway() {
    if (firstChild == null || indexOf(firstChild!) == 0) return;
    for (var row = firstChild; row != null; row = childAfter(row)) {
      _data(row).layoutOffset = null;
    }
  }

  /// Puts [anchor] back where it stood and measures the rows below it from
  /// there, returning what the scroll offset has to move by to match.
  double _layOutBelow(_Held anchor) {
    final box = constraints.asBoxConstraints();
    var row = anchor.row..layout(box, parentUsesSize: true);
    _data(row).layoutOffset = anchor.top - paintExtentOf(row);
    for (var before = childBefore(row); before != null;) {
      if (indexOf(before) != indexOf(row) - 1) break;
      before.layout(box, parentUsesSize: true);
      _data(before).layoutOffset =
          _data(row).layoutOffset! - paintExtentOf(before);
      row = before;
      before = childBefore(row);
    }
    // Rows the loop could not reach have stale offsets; unset ones are rebuilt.
    for (var far = childBefore(row); far != null; far = childBefore(far)) {
      _data(far).layoutOffset = null;
    }

    final start = _data(row).layoutOffset!;
    final startsList = indexOf(row) == 0 && row == firstChild;
    if (start >= -precisionErrorTolerance &&
        !(startsList && start > precisionErrorTolerance)) {
      return 0;
    }
    for (RenderBox? each = row; each != null; each = childAfter(each)) {
      final data = _data(each);
      if (data.layoutOffset != null) {
        data.layoutOffset = data.layoutOffset! - start;
      }
    }
    for (final held in _held) {
      held.top -= start;
    }
    return -start;
  }

  void _remember() {
    if (geometry!.scrollOffsetCorrection != null) return;
    final from = constraints.scrollOffset;
    final to = from + constraints.remainingPaintExtent;
    // The start header and the oldest message regroup as history pages in above.
    final oldest = childManager.childCount - 2;
    final whole = <_Held>[];
    final cut = <_Held>[];
    final ends = <_Held>[];
    for (var row = lastChild; row != null; row = childBefore(row)) {
      final start = childScrollOffset(row);
      if (start == null) continue;
      final top = start + paintExtentOf(row);
      if (top <= from || start >= to) continue;
      final held = _Held(row, top);
      if (indexOf(row) >= oldest) {
        ends.add(held);
      } else if (start >= from && top <= to) {
        whole.add(held);
      } else {
        cut.add(held);
      }
    }
    _held = [...whole, ...cut, ...ends];
  }

  double _topOf(RenderBox row) => childScrollOffset(row)! + paintExtentOf(row);

  SliverMultiBoxAdaptorParentData _data(RenderBox row) =>
      row.parentData! as SliverMultiBoxAdaptorParentData;
}
