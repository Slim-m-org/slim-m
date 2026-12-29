// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The quiet word "Default" in an open list, at the end of the row that is the default right now.
///
/// A closed control shows its value alone: a mark right behind a name reads as part of it.
library;

import 'package:flutter/material.dart';

import '../../app_metrics.dart';
import '../../app_tokens.dart';
import '../../app_typography.dart';

/// The word the mark draws.
const String kDefaultMarkWord = 'Default';

/// [name] as a screen reader says it when it carries the mark.
String defaultChoiceSemantics(String name, {required bool isDefault}) =>
    isDefault ? '$name, default' : name;

/// A list row's [name] with the mark at the far end of the line, on the name's baseline.
/// The name takes a second line before it is cut for the mark, so [name] must be free to wrap.
class AppDefaultMarked extends StatelessWidget {
  const AppDefaultMarked({
    super.key,
    required this.name,
    required this.isDefault,
    this.style = AppText.caption,
  });

  final Widget name;
  final bool isDefault;

  /// A step of the type scale smaller than the name beside it.
  final TextStyle style;

  static const double gap = AppSpacing.s8;

  @override
  Widget build(BuildContext context) {
    if (!isDefault) return name;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: gap,
      children: [
        Expanded(child: name),
        // Said by the control's own label instead, see [defaultChoiceSemantics].
        ExcludeSemantics(
          child: Text(
            kDefaultMarkWord,
            maxLines: 1,
            softWrap: false,
            style: style.copyWith(
              color: tokens.textSecondary,
              fontWeight: AppWeights.regular,
            ),
          ),
        ),
      ],
    );
  }
}
