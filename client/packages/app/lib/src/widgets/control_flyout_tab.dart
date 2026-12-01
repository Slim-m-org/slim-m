// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The tab a control in a vertical card shows on its right edge for its options, which open as a flyout beside it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// The drawn width of the chevron, past the card's own edge.
const double kFlyoutTabChip = 16;

/// The room every row of a vertical card keeps for [ControlFlyoutTab], so a tool gaining options never moves its neighbours.
///
/// A full hit target wide, with the chevron drawn at its card-side end and the rest left clear.
double flyoutTabWidth(BuildContext context) =>
    AppTouchTargets.of(context) ? AppSizes.rowTouch : AppSizes.rowPointer;

const _tabRadius = BorderRadius.horizontal(
  right: Radius.circular(AppRadii.control),
);

/// A chevron tab that opens [label]'s options; an empty slot of the same width while [onPressed] is null.
class ControlFlyoutTab extends StatelessWidget {
  const ControlFlyoutTab({
    super.key,
    required this.label,
    required this.onPressed,
    this.active = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final press = onPressed;
    if (press == null) {
      return SizedBox(width: flyoutTabWidth(context));
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        button: true,
        label: label,
        child: AppInsetFocus(
          builder: (context, onFocusChange, focused) => InkWell(
            onTap: press,
            focusColor: Colors.transparent,
            onFocusChange: onFocusChange,
            borderRadius: _tabRadius,
            child: SizedBox(
              width: flyoutTabWidth(context),
              height: flyoutTabWidth(context),
              // The card's own right padding sits first in the slot.
              child: Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  margin: const EdgeInsets.only(left: AppSpacing.s4),
                  width: kFlyoutTabChip,
                  height: AppSizes.icon28,
                  decoration: BoxDecoration(
                    color: active ? tokens.accentSoft : tokens.surfaceRaised,
                    borderRadius: _tabRadius,
                    // No left edge: the card's own border is the seam.
                    border: Border(
                      top: BorderSide(color: tokens.borderSubtle),
                      right: BorderSide(color: tokens.borderSubtle),
                      bottom: BorderSide(color: tokens.borderSubtle),
                    ),
                  ),
                  foregroundDecoration: appInsetFocusDecoration(
                    context,
                    focused: focused,
                    borderRadius: _tabRadius,
                  ),
                  child: Icon(
                    AppIcons.chevronRight,
                    size: AppSizes.icon16,
                    color: active ? tokens.accent : tokens.textSecondary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
