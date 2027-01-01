// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The transcript's list, which keeps a scrolled-up reader's place.
///
/// A reversed list measures from the newest row, so anything that arrives,
/// grows or leaves below the reader would move what they are reading. This
/// sliver remembers where the rows on screen stood and lays the others out
/// around them, moving the scroll offset by exactly what changed below.
/// At the newest message it does nothing, so the list follows.
///
/// A jump works the same way with one row chosen: the rows up to it are laid
/// out, so its place is measured rather than estimated, and it stays in the
/// middle while rows around it change, until something scrolls the list.
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// One jump's hold on its row; a new jump is a new one, even to the same message.
class TranscriptLanding {
  TranscriptLanding({
    required this.token,
    required this.messageId,
    this.onPlaced,
  });

  final int token;
  final String messageId;

  /// Called after the frame that first laid the row out in its place.
  final VoidCallback? onPlaced;

  bool _placed = false;
  bool _held = true;

  void _place() {
    if (_placed) return;
    _placed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => onPlaced?.call());
  }
}

class TranscriptList extends ListView {
  const TranscriptList({
    super.key,
    super.controller,
    super.reverse,
    super.shrinkWrap,
    super.padding,
    super.semanticChildCount,
    required super.childrenDelegate,
    this.landing,
    this.landingIndex,
  }) : super.custom();

  /// The jump to keep in the middle, and the slot its row has now; no slot while the row is not loaded.
  final TranscriptLanding? landing;
  final int? landingIndex;

  @override
  Widget buildChildLayout(BuildContext context) => _HeldSliverList(
    delegate: childrenDelegate,
    landing: landing,
    landingIndex: landingIndex,
  );
}

class _HeldSliverList extends SliverList {
  const _HeldSliverList({
    required super.delegate,
    required this.landing,
    required this.landingIndex,
  });

  final TranscriptLanding? landing;
  final int? landingIndex;

  @override
  RenderSliverList createRenderObject(BuildContext context) =>
      _RenderHeldSliverList(
        childManager: context as SliverMultiBoxAdaptorElement,
      )..land(landing, landingIndex);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeldSliverList renderObject,
  ) => renderObject.land(landing, landingIndex);
}

/// Within this of the newest end, a wheel notch or a nudge, the reader is at
/// the bottom: arrivals are followed and count as read.
const double kTranscriptBottomSlop = 48;

/// Where a row's top edge stood, in the list's own scroll coordinates.
class _Held {
  _Held(this.row, this.index, this.top);

  final RenderBox row;
  final int index;
  double top;
}

class _RenderHeldSliverList extends RenderSliverList {
  _RenderHeldSliverList({required super.childManager});

  /// A burst longer than this is left to the list's own estimate.
  static const int _mostBuiltBelow = 200;

  /// Less than this is rounding, not somebody scrolling.
  static const double _still = 0.01;

  /// Rows on screen after the last layout, best anchor first.
  List<_Held> _held = const [];
  bool _wasReadingBack = false;

  TranscriptLanding? _landing;
  int? _landingIndex;

  /// Where the last layout left the list, so that a scroll since then shows.
  double _leftAt = 0;

  void land(TranscriptLanding? landing, int? index) {
    if (identical(landing, _landing) && index == _landingIndex) return;
    _landing = landing;
    _landingIndex = index;
    markNeedsLayout();
  }

  @override
  void performLayout() {
    _layOut(_landedRow());
    _leftAt = _pixels + (geometry!.scrollOffsetCorrection ?? 0);
  }

  /// The list's own scroll position, padding under the newest row included.
  double get _pixels =>
      constraints.scrollOffset +
      constraints.precedingScrollExtent -
      (constraints.viewportMainAxisExtent - constraints.remainingPaintExtent);

  /// The row of the jump being held, built if it is not; null once the hold is over.
  _Held? _landedRow() {
    final landing = _landing;
    final index = _landingIndex;
    if (landing == null || !landing._held) return null;
    if (!constraints.viewportMainAxisExtent.isFinite) return null;
    final scrolled = (_pixels - _leftAt).abs() > _still;
    if (landing._placed && (index == null || scrolled)) {
      landing._held = false;
      return null;
    }
    if (index == null) return null;
    final seen = _rowsHeld.where((h) => indexOf(h.row) == index).firstOrNull;
    // At the newest message the list follows arrivals, as it does without a jump.
    if (landing._placed && _atBottom && seen != null && index > seen.index) {
      landing._held = false;
      return null;
    }
    final row = seen?.row ?? _walkTo(index);
    if (row == null) return null;
    landing._place();
    if (seen != null) return seen;
    final held = _Held(row, index, _topOf(row));
    _held = [held];
    return held;
  }

  Iterable<_Held> get _rowsHeld => _held.where((h) => h.row.parent == this);

  /// Lays out every row between the ones already built and the one at [index],
  /// and what goes below it, so that its offset is a sum of real heights.
  RenderBox? _walkTo(int index) {
    final box = constraints.asBoxConstraints();
    final first = firstChild;
    // After the rows were replaced, only the newest one's offset is known: zero.
    final known = _rowsHeld.any((h) => indexOf(h.row) == h.index);
    if (first == null ||
        childScrollOffset(first) == null ||
        (!known && indexOf(first) > 0)) {
      collectGarbage(childCount, 0);
      if (!addInitialChild()) return null;
    }
    firstChild!.layout(box, parentUsesSize: true);
    while (indexOf(firstChild!) > index) {
      if (!_addBelow(box)) return null;
    }
    var row = firstChild!;
    while (indexOf(row) < index) {
      final above = _layOutNext(row, box);
      if (above == null) return null;
      row = above;
    }
    final room =
        constraints.viewportMainAxisExtent +
        RenderAbstractViewport.defaultCacheExtent;
    while (childScrollOffset(row)! - childScrollOffset(firstChild!)! < room) {
      if (indexOf(firstChild!) == 0 || !_addBelow(box)) break;
    }
    return row;
  }

  bool _addBelow(BoxConstraints box) {
    final above = childScrollOffset(firstChild!)!;
    final row = insertAndLayoutLeadingChild(box, parentUsesSize: true);
    if (row == null) return false;
    _data(row).layoutOffset = above - paintExtentOf(row);
    return true;
  }

  /// The row above [row], laid out on top of it; null past the oldest one.
  RenderBox? _layOutNext(RenderBox row, BoxConstraints box) {
    var next = childAfter(row);
    if (next != null && indexOf(next) == indexOf(row) + 1) {
      next.layout(box, parentUsesSize: true);
    } else {
      next = insertAndLayoutChild(box, after: row, parentUsesSize: true);
    }
    if (next == null) return null;
    _data(next).layoutOffset = _topOf(row);
    return next;
  }

  /// How far the list has to scroll for [row] to stand in its middle, or as
  /// near to it as the ends allow. One taller than the list shows its top.
  double _toMiddle(RenderBox row) {
    final box = constraints.asBoxConstraints();
    final viewport = constraints.viewportMainAxisExtent;
    final before = constraints.precedingScrollExtent;
    final spare = paintExtentOf(row) - viewport;
    // Whole pixels, or the text is drawn soft.
    final wanted =
        (before + childScrollOffset(row)! + (spare > 0 ? spare : spare / 2))
            .roundToDouble();
    var highest = row;
    while (before + _topOf(highest) < wanted + viewport) {
      final next = _layOutNext(highest, box);
      if (next == null) break;
      highest = next;
    }
    final most = before + _topOf(highest) - viewport;
    final correction = math.max(0, math.min(wanted, most)) - _pixels;
    return correction.abs() > _still ? correction : 0;
  }

  void _layOut(_Held? landed) {
    final anchor = landed ?? _rowsHeld.firstOrNull;
    final arrived = anchor != null && indexOf(anchor.row) > anchor.index;
    // A long scroll in the same frame as arrivals must not carry past them.
    if (landed == null && _atBottom && !(arrived && _wasReadingBack)) {
      final pixels =
          constraints.scrollOffset + constraints.precedingScrollExtent;
      if (arrived && constraints.scrollOffset > 0) {
        geometry = SliverGeometry(scrollOffsetCorrection: -pixels);
        return;
      }
      _restartIfAway();
      super.performLayout();
      _remember();
      return;
    }
    if (anchor != null) {
      final below = _layOutBelow(anchor, arrived: arrived);
      final correction = landed == null ? below : _toMiddle(landed.row);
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
    final correction = math.max(moved, -constraints.scrollOffset);
    if (correction.abs() > precisionErrorTolerance) {
      anchor!.top += moved;
      geometry = SliverGeometry(scrollOffsetCorrection: correction);
      return;
    }
    _remember();
  }

  bool get _atBottom =>
      constraints.scrollOffset <=
      math.max(0, kTranscriptBottomSlop - constraints.precedingScrollExtent);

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
  double _layOutBelow(_Held anchor, {required bool arrived}) {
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
    // Unread rows are all measured, so no one correction can step over them.
    if (arrived && row == firstChild && indexOf(row) <= _mostBuiltBelow) {
      while (indexOf(row) > 0) {
        final before = insertAndLayoutLeadingChild(box, parentUsesSize: true);
        if (before == null) break;
        _data(before).layoutOffset =
            _data(row).layoutOffset! - paintExtentOf(before);
        row = before;
      }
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
    // Never past the newest end, which would open a gap under it.
    return math.max(-start, -constraints.scrollOffset);
  }

  void _remember() {
    if (geometry!.scrollOffsetCorrection != null) return;
    _wasReadingBack = !_atBottom;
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
      final held = _Held(row, indexOf(row), top);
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
