// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A comment's body, with each `@name` in the accent colour.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

final _mention = RegExp(r'(?<![\w@])@(?:\[[^\]]+\]|[\w.-]+)');

class CanvasCommentText extends StatelessWidget {
  const CanvasCommentText({super.key, required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final base = AppText.ui.copyWith(color: tokens.textPrimary);
    final spans = <InlineSpan>[];
    var from = 0;
    for (final match in _mention.allMatches(text)) {
      if (match.start > from) {
        spans.add(TextSpan(text: text.substring(from, match.start)));
      }
      spans.add(
        TextSpan(
          text: match.group(0),
          style: TextStyle(color: tokens.accent, fontWeight: AppWeights.medium),
        ),
      );
      from = match.end;
    }
    if (from < text.length) spans.add(TextSpan(text: text.substring(from)));
    return Text.rich(TextSpan(style: base, children: spans));
  }
}
