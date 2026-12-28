// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Scrolling that still arrives when its length is zero.
library;

import 'package:flutter/widgets.dart';

extension ScrollGlide on ScrollController {
  /// [animateTo], or a jump for the zero length reduced motion hands out,
  /// which [animateTo] cannot run.
  Future<void> glideTo(
    double offset, {
    required Duration duration,
    required Curve curve,
  }) async {
    if (duration == Duration.zero) return jumpTo(offset);
    await animateTo(offset, duration: duration, curve: curve);
  }
}

extension PageGlide on PageController {
  /// [animateToPage], or a jump for a zero length.
  Future<void> glideToPage(
    int page, {
    required Duration duration,
    required Curve curve,
  }) async {
    if (duration == Duration.zero) return jumpToPage(page);
    await animateToPage(page, duration: duration, curve: curve);
  }
}
