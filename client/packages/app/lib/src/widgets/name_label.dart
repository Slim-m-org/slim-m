// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A label that may name what belongs to somebody, such as "Ada's screen", on one line.
///
/// A long name gives way and "'s screen" stays; the whole label is in the tooltip and for screen readers.
library;

import 'package:flutter/material.dart';

class NameLabel extends StatelessWidget {
  const NameLabel(this.label, {super.key, this.style});

  final String label;
  final TextStyle? style;

  static final _owned = RegExp(r"'s (screen|camera|stream)$");

  /// Whether [label] ends in something of somebody's, which is what must not be cut off.
  static bool namesPossession(String label) => _owned.hasMatch(label);

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      if (_width(context, label) <= box.maxWidth) return _text(label);
      final found = _owned.firstMatch(label)?.group(0);
      // Where even the suffix has no room beside a few letters, the label is cut as one.
      final suffix =
          found != null && box.maxWidth >= _width(context, found) * 1.5
          ? found
          : null;
      // Manual, so a long press on a tile still opens its menu; a mouse hovers it all the same.
      return Tooltip(
        message: label,
        triggerMode: TooltipTriggerMode.manual,
        excludeFromSemantics: true,
        child: Semantics(
          label: label,
          excludeSemantics: true,
          child: suffix == null
              ? _text(label)
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: _text(
                        label.substring(0, label.length - suffix.length),
                      ),
                    ),
                    _text(suffix),
                  ],
                ),
        ),
      );
    },
  );

  // Sized to what is drawn, or a cut name leaves a gap before "'s screen".
  Widget _text(String text) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    textWidthBasis: TextWidthBasis.longestLine,
    style: style,
  );

  double _width(BuildContext context, String text) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      maxLines: 1,
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final width = painter.width;
    painter.dispose();
    return width;
  }
}
