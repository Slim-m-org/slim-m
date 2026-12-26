// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The quiet word "Default" beside the name of the choice that is the default right now.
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

/// [name] with the mark on its baseline; the name is cut short before the mark is.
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

  static const double gap = AppSpacing.s4;

  @override
  Widget build(BuildContext context) {
    if (!isDefault) return name;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      spacing: gap,
      children: [
        Flexible(child: name),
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
