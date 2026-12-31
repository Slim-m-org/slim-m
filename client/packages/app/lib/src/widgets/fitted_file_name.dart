// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A file name cut in the middle only as far as the width it is given asks.
library;

import 'package:flutter/material.dart';

import '../file_name.dart';

class FittedFileName extends StatelessWidget {
  const FittedFileName(this.name, {super.key, required this.style});

  final String name;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final base = DefaultTextStyle.of(context).style.merge(style);
    return LayoutBuilder(
      builder: (context, constraints) {
        bool fits(String text) {
          final painter = TextPainter(
            text: TextSpan(text: text, style: base),
            textDirection: direction,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final width = painter.width;
          painter.dispose();
          return width <= constraints.maxWidth;
        }

        var short = name;
        if (!fits(name)) {
          var low = 1;
          var high = name.characters.length;
          while (low < high) {
            final kept = (low + high + 1) ~/ 2;
            if (fits(_cut(kept))) {
              low = kept;
            } else {
              high = kept - 1;
            }
          }
          short = _cut(low);
        }
        final text = Text(
          short,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        );
        if (short == name) return text;
        return Tooltip(
          message: name,
          excludeFromSemantics: true,
          child: Semantics(
            label: name,
            child: ExcludeSemantics(child: text),
          ),
        );
      },
    );
  }

  String _cut(int kept) {
    final head = (kept * 0.6).ceil();
    return shortFileName(name, head: head, tail: kept - head);
  }
}
