// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How much of the top of a stage box a floating notice hangs over.
library;

import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// What must be pressed at the top of a tile moves [height] down to stay clear of the notice.
class StageCover extends InheritedWidget {
  const StageCover({super.key, required this.height, required super.child});

  final double height;

  static double of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<StageCover>()?.height ?? 0;

  /// [child], whose box starts [top] under the box this is asked from.
  static Widget below(double top, Widget child) => Builder(
    builder: (context) =>
        StageCover(height: math.max(0, of(context) - top), child: child),
  );

  @override
  bool updateShouldNotify(StageCover oldWidget) => oldWidget.height != height;
}
