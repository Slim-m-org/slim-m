// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The inset for a bar on a phone's bottom edge: part of the home indicator's
/// strip, not all of it, so the bar sits low without touching the indicator.
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// How far into the bottom safe area a bar may sit.
const double kBottomEdgeTuck = 12;

/// The bottom inset for a bar given the platform's [safeBottom]; never under half of it.
double bottomEdgeInset(double safeBottom) =>
    math.max(safeBottom - kBottomEdgeTuck, safeBottom / 2);

/// [SafeArea] for the bottom edge only, see [bottomEdgeInset]; its child sees no bottom padding left.
class BottomEdgeSafeArea extends StatelessWidget {
  const BottomEdgeSafeArea({
    super.key,
    required this.child,
    this.left = true,
    this.right = true,
    this.bottom = true,
  });

  final Widget child;

  /// Off for a child that reaches the edge itself; the tree keeps its shape, so a focused field inside survives the switch.
  final bool bottom;

  final bool left;
  final bool right;

  @override
  Widget build(BuildContext context) {
    final safeBottom = bottom ? MediaQuery.paddingOf(context).bottom : 0.0;
    return SafeArea(
      top: false,
      bottom: false,
      left: left,
      right: right,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomEdgeInset(safeBottom)),
        child: MediaQuery.removePadding(
          context: context,
          removeBottom: bottom,
          child: child,
        ),
      ),
    );
  }
}
