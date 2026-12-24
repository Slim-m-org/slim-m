// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Keeps the rail on the same channels when its rows change height, which
/// happens as a finger takes over from a mouse or the other way round.
library;

import 'package:flutter/widgets.dart';

/// Whether the next layout is the one that resizes the rows.
class RailPlace {
  bool? _touch;
  bool _resizing = false;

  /// Told the rows' density on every build of the list.
  void follow({required bool touch}) {
    final changed = _touch != null && _touch != touch;
    _touch = touch;
    if (!changed) return;
    _resizing = true;
    WidgetsBinding.instance.addPostFrameCallback((_) => _resizing = false);
  }
}

/// Scales the offset with the content once, in the layout [place] announced.
class RailPlacePhysics extends ScrollPhysics {
  const RailPlacePhysics(this.place, {super.parent});

  final RailPlace place;

  @override
  RailPlacePhysics applyTo(ScrollPhysics? ancestor) =>
      RailPlacePhysics(place, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    final before = oldPosition.maxScrollExtent + oldPosition.viewportDimension;
    if (!place._resizing || before <= 0) {
      return super.adjustPositionForNewDimensions(
        oldPosition: oldPosition,
        newPosition: newPosition,
        isScrolling: isScrolling,
        velocity: velocity,
      );
    }
    place._resizing = false;
    final after = newPosition.maxScrollExtent + newPosition.viewportDimension;
    return (oldPosition.pixels * after / before).clamp(
      newPosition.minScrollExtent,
      newPosition.maxScrollExtent,
    );
  }
}
