// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The small warning mark on a mic that is on but not sending sound, so it never reads as the slashed muted mic.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// Finds the badge in a test; nothing else on a mic control carries it.
const micTroubleBadgeKey = Key('mic-trouble-badge');

class MicTroubleBadge extends StatelessWidget {
  const MicTroubleBadge({super.key = micTroubleBadgeKey});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return ExcludeSemantics(
      child: Icon(
        AppIcons.warning,
        size: AppSizes.icon12,
        color: tokens.warnText,
      ),
    );
  }
}

/// [child], a mic button of any shape, with the badge on its corner while [marked].
class MicTroubleMarked extends StatelessWidget {
  const MicTroubleMarked({
    super.key,
    required this.marked,
    required this.child,
  });

  final bool marked;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!marked) return child;
    // A touch target pads the glyph further in, so the badge follows it.
    final inset = AppTouchTargets.of(context) ? AppSpacing.s8 : 2.0;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(top: inset, right: inset, child: const MicTroubleBadge()),
      ],
    );
  }
}
