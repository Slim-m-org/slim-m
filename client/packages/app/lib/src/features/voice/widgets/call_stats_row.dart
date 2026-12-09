// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One dense row of the call stats panel: a short label and its numbers.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class CallStatsRow extends StatelessWidget {
  const CallStatsRow({
    super.key,
    required this.label,
    required this.value,
    this.icon,
  });

  final String label;

  /// Lines are separated by newlines and set in mono.
  final String value;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      container: true,
      label: '$label: ${value.replaceAll('\n', ', ')}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s12,
          vertical: AppSpacing.s8,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: AppSpacing.s8,
          children: [
            // Every row reserves the icon slot, so the labels and values line up whether or not it has one.
            SizedBox(
              width: AppSizes.icon16,
              child: icon == null
                  ? null
                  : Icon(
                      icon,
                      size: AppSizes.icon16,
                      color: tokens.textSecondary,
                    ),
            ),
            Expanded(
              flex: 2,
              child: Text(
                label,
                style: AppText.ui.copyWith(color: tokens.textSecondary),
              ),
            ),
            Expanded(
              flex: 5,
              child: Text(
                value,
                style: AppText.micro.copyWith(
                  fontFamily: AppFonts.mono,
                  color: tokens.textPrimary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
