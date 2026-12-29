// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The shape a role and a linked account share on the profile card.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class ProfilePill extends StatelessWidget {
  const ProfilePill({
    super.key,
    required this.mark,
    this.label,
    this.selected = false,
    this.minHeight = 0,
  });

  final double minHeight;

  /// A dot, a brand mark or a glyph, [AppSizes.icon12] wide.
  final Widget mark;
  final String? label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      constraints: BoxConstraints(minHeight: minHeight),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: selected ? tokens.accentSoft : tokens.surfaceBase,
        border: Border.all(color: tokens.borderSubtle),
        borderRadius: BorderRadius.circular(AppRadii.control),
      ),
      child: Row(
        // Centred, so a pill taller than its line keeps the line in the middle.
        mainAxisSize: MainAxisSize.min,
        spacing: AppSpacing.s4,
        children: [
          mark,
          if (label case final label?)
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(
                  color: tokens.textPrimary,
                  fontWeight: AppWeights.medium,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
