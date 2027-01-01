// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the permission names need from the grid: a name column no narrower
/// than their longest word, and rows as tall as their wrapped text.
///
/// Measured up front because the names and their cells sit in two separate
/// columns, which only stay level if both are told the same height.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// Around a name inside the label column.
const gridLabelPadding = EdgeInsets.only(
  left: AppSpacing.s16,
  right: AppSpacing.s8,
);

/// Lays names out the way the `Text` in [context] will draw them.
class GridNameMeasure {
  GridNameMeasure.of(BuildContext context)
    : _style = DefaultTextStyle.of(context).style
          .merge(AppText.ui)
          .merge(
            // Measured as it is drawn: the typeface's heaviest face is 600.
            MediaQuery.boldTextOf(context)
                ? const TextStyle(fontWeight: AppWeights.semi)
                : null,
          ),
      _scaler = MediaQuery.textScalerOf(context),
      _direction = Directionality.of(context),
      _heightBehavior = DefaultTextHeightBehavior.maybeOf(context),
      _locale = Localizations.maybeLocaleOf(context);

  final TextStyle _style;
  final TextScaler _scaler;
  final TextDirection _direction;
  final TextHeightBehavior? _heightBehavior;
  final Locale? _locale;

  Size _size(String text, double maxWidth, [TextStyle? own]) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: _style.merge(own)),
      textDirection: _direction,
      textScaler: _scaler,
      textHeightBehavior: _heightBehavior,
      locale: _locale,
    )..layout(maxWidth: maxWidth);
    final size = painter.size;
    painter.dispose();
    return size;
  }

  /// The column width, padding included, at which no name breaks mid-word.
  double columnWidthFor(Iterable<String> names) {
    var longest = 0.0;
    for (final word in names.expand((name) => name.split(' '))) {
      longest = math.max(longest, _size(word, double.infinity).width);
    }
    return longest.ceilToDouble() + gridLabelPadding.horizontal;
  }

  /// The widest of [words] in [style], none of which should be broken.
  double widest(Iterable<String> words, TextStyle style) => words.fold(
    0,
    (most, word) => math.max(
      most,
      _size(word, double.infinity, style).width.ceilToDouble(),
    ),
  );

  /// How tall [text] wraps to in [width], with room around it, never under [floor].
  double wrappedHeight(
    String text,
    TextStyle style, {
    required double width,
    required double floor,
  }) => math.max(
    floor,
    _size(text, math.max(0, width), style).height.ceilToDouble() +
        AppSpacing.s8,
  );

  /// How tall [name]'s row is in a column [width] wide, never under [floor].
  double rowHeight(
    String name, {
    required double width,
    required double floor,
  }) {
    final text = _size(
      name,
      math.max(0, width - gridLabelPadding.horizontal),
    ).height;
    return math.max(floor, text.ceilToDouble() + AppSpacing.s8);
  }
}
