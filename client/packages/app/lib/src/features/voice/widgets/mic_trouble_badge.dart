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
