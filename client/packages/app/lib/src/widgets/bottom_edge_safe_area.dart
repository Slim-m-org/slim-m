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
  });

  final Widget child;

  final bool left;
  final bool right;

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    return SafeArea(
      top: false,
      bottom: false,
      left: left,
      right: right,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomEdgeInset(bottom)),
        child: MediaQuery.removePadding(
          context: context,
          removeBottom: true,
          child: child,
        ),
      ),
    );
  }
}
