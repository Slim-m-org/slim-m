// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether a settings row has room for its value beside its label.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_design_system/design_system.dart';

/// How wide [text] is on one line, as a [Text] in [style] draws it here.
double lineWidthOf(BuildContext context, String text, TextStyle style) {
  final isBold = MediaQuery.boldTextOf(context);
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: DefaultTextStyle.of(context).style
          .merge(style)
          // Measured as it is drawn: the typeface's heaviest face is 600.
          .merge(isBold ? const TextStyle(fontWeight: AppWeights.semi) : null),
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width.ceilToDouble();
}

/// How wide [label] is with its "Default" mark, if it carries one.
double choiceWidthOf(
  BuildContext context,
  String label, {
  required bool isDefault,
}) {
  final name = lineWidthOf(context, label, AppText.ui);
  if (!isDefault) return name;
  final mark = lineWidthOf(
    context,
    kDefaultMarkWord,
    AppText.caption.copyWith(fontWeight: AppWeights.regular),
  );
  return name + AppDefaultMarked.gap + mark;
}
