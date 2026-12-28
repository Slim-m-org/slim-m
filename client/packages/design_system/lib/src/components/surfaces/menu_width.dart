// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How wide an [AppMenu] has to be for its entries to be read whole.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app_metrics.dart';
import '../../app_typography.dart';
import '../../touch_targets.dart';
import 'default_mark.dart';
import 'menu.dart';

/// Past this an entry, a name someone chose, is cut instead.
const double _widest = 360;

/// The card's border and padding with the row's own, which no label may use.
const double _rowInsets = 34;

/// [asked], widened to the longest entry among [children]'s [AppMenuItem]s.
double appMenuWidth(
  BuildContext context,
  double asked,
  List<Widget> children,
) {
  final touch = AppTouchTargets.of(context);
  final base = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
  final scaler = MediaQuery.textScalerOf(context);
  double textWidth(String text, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: base.merge(style)),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }

  var needed = asked;
  for (final item in children.whereType<AppMenuItem>()) {
    final gap = (item.touch ?? touch) ? AppSpacing.s12 : AppSpacing.s8;
    var width = _rowInsets +
        textWidth(
          item.label,
          (item.touch ?? touch) ? AppText.body : AppText.ui,
        );
    if (item.leading != null || item.leadingWidget != null) {
      width += AppSizes.icon16 + gap;
    }
    if (item.trailing != null || item.selected || item.submenu) {
      width += AppSizes.icon16 + gap;
    }
    if (item.isDefault) {
      width +=
          AppDefaultMarked.gap + textWidth(kDefaultMarkWord, AppText.caption);
    }
    needed = math.max(needed, width.ceilToDouble());
  }
  final window = MediaQuery.sizeOf(context).width - AppSpacing.s16;
  return math.max(asked, math.min(needed, math.min(_widest, window)));
}
