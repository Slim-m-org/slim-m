// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A section's title line on the Themes page, with its buttons, and the dashed tile a section shows when it holds nothing.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/dashed_edge.dart';

class ThemeSectionHeader extends StatelessWidget {
  const ThemeSectionHeader({
    super.key,
    required this.title,
    this.actions = const [],
  });

  final String title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s24, bottom: 10),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: AppSizes.controlMd),
        child: Row(
          spacing: AppSpacing.s8,
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: AppText.ui.copyWith(
                    color: tokens.textPrimary,
                    fontWeight: AppWeights.semi,
                  ),
                ),
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

/// A section with nothing in it: what it holds and how to add one, in a
/// dashed tile inset like a card.
class ThemeEmptyTile extends StatelessWidget {
  const ThemeEmptyTile({super.key, required this.title, required this.next});

  final String title;

  /// The step that fills the section.
  final String next;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return CustomPaint(
      foregroundPainter: DashedEdge(tokens.borderStrong),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s16,
          vertical: AppSpacing.s20,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: AppText.ui.copyWith(color: tokens.textPrimary)),
            const SizedBox(height: 2),
            Text(
              next,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
