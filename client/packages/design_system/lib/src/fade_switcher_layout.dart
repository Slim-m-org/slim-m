// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The layout every [AnimatedSwitcher] with keyed children and its own default fade needs.
library;

import 'package:flutter/widgets.dart';

/// Stacks the children of an [AnimatedSwitcher], each key once: a child that comes back while it still fades out replaces its fading self.
/// The switcher's own layout drops only the fading twin of the current child, so two older ones of one key break the stack.
Widget fadeSwitcherLayout(
  Widget? current,
  List<Widget> previous, {
  AlignmentGeometry alignment = Alignment.center,
  StackFit fit = StackFit.loose,
}) {
  final byKey = <Key?, Widget>{};
  for (final child in [...previous, if (current != null) current]) {
    // Taken out first, so the newest also moves to the front.
    byKey.remove(child.key);
    byKey[child.key] = child;
  }
  return Stack(alignment: alignment, fit: fit, children: [...byKey.values]);
}
