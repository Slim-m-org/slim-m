// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How much of the visible view the mention list cannot use: everything on
/// screen that is not the list itself.
///
/// It is a reserve rather than the room, so it does not change while the
/// keyboard rises or the window resizes; the room is the visible height
/// minus it, read fresh each frame.
library;

import 'package:flutter/rendering.dart';

/// The reserve around [list], or null before it has a size to measure.
double? autocompleteReserve(
  RenderBox list, {
  required double visibleHeight,
  required double topClearance,
}) {
  if (!list.attached || !list.hasSize) return null;
  final flex = _boundedFlexAbove(list);
  if (flex != null) return _reserveInFlex(flex, list, visibleHeight);
  // A bottom-anchored list (an overlay follower): its own bottom edge is the floor.
  final bottom = list.localToGlobal(Offset(0, list.size.height)).dy;
  return visibleHeight - bottom + topClearance;
}

/// The nearest vertical [RenderFlex] that bounds its children's height, when
/// [list] sits in one of its fixed-size children.
RenderFlex? _boundedFlexAbove(RenderBox list) {
  RenderObject child = list;
  for (var p = list.parent; p != null; child = p, p = p.parent) {
    if (p is! RenderBox || !p.hasSize) continue;
    if (!p.constraints.hasBoundedHeight) continue;
    if (p is! RenderFlex || p.direction != Axis.vertical) return null;
    // A shrink-wrapped column has no slack to give up, so it is no container.
    if (!_hasFlexChild(p)) continue;
    final data = child.parentData;
    final fixed = data is FlexParentData && (data.flex ?? 0) == 0;
    return fixed ? p : null;
  }
  return null;
}

bool _hasFlexChild(RenderFlex flex) {
  for (var c = flex.firstChild; c != null; c = flex.childAfter(c)) {
    if (((c.parentData! as FlexParentData).flex ?? 0) > 0) return true;
  }
  return false;
}

double? _reserveInFlex(RenderFlex flex, RenderBox list, double visibleHeight) {
  var fixed = 0.0;
  for (var c = flex.firstChild; c != null; c = flex.childAfter(c)) {
    final data = c.parentData! as FlexParentData;
    if ((data.flex ?? 0) == 0) fixed += c.size.height;
  }
  final top = flex.localToGlobal(Offset.zero).dy;
  final belowFlex = visibleHeight - (top + flex.size.height);
  return top + belowFlex + fixed - list.size.height;
}
