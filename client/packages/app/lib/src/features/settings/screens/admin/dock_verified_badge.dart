// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The "Verified" mark a module from the official registry carries.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// A "Verified" mark for a module from the official registry: the icon alone,
/// named by its tooltip and semantics label so a row stays on one line.
///
/// [tapToShow] also opens the tooltip on a tap. That is an owner exception to
/// desktop-vs-mobile.md "never a tooltip on touch" (owner, 2026-11-02): the
/// consent sheet shows only the badge, and a finger cannot hover. The sentence
/// is also the semantics label, so the tooltip is never the only carrier.
/// Rows leave it off so a tap on the badge still opens the row.
class DockVerifiedBadge extends StatelessWidget {
  const DockVerifiedBadge({
    super.key,
    this.message = 'Verified',
    this.tapToShow = false,
  });

  final String message;
  final bool tapToShow;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final badge = Tooltip(
      message: message,
      // The Semantics below already names it.
      excludeFromSemantics: true,
      triggerMode: tapToShow ? TooltipTriggerMode.tap : null,
      child: Semantics(
        label: message,
        child: ExcludeSemantics(
          child: Icon(
            AppIcons.verified,
            size: AppSizes.icon16,
            color: tokens.accent,
          ),
        ),
      ),
    );
    if (!tapToShow) return badge;
    return AppTouchHitArea(alignment: Alignment.centerLeft, child: badge);
  }
}
