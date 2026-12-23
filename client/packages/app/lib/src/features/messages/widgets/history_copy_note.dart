// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Stands above the oldest message of a channel that is still being filled, in
/// place of the words that say it starts there.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/breakpoints.dart';

class HistoryCopyNote extends StatelessWidget {
  const HistoryCopyNote({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final gutter = paneGutterOf(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        gutter,
        AppSpacing.s16,
        gutter,
        AppSpacing.s8,
      ),
      child: Row(
        spacing: AppSpacing.s8,
        children: [
          Icon(
            AppIcons.clock,
            size: AppSizes.icon16,
            color: tokens.textSecondary,
          ),
          Expanded(
            child: Text(
              'History is still being copied. Older messages follow.',
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ),
        ],
      ),
    );
  }
}
