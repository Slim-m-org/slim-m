// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Flutter bar above a web app's page: back, its title, who is playing and
/// full screen. It lies outside the page's rectangle, so it is never covered.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class WebAppHeader extends StatelessWidget {
  const WebAppHeader({
    super.key,
    required this.title,
    required this.playing,
    required this.fullscreen,
    required this.onBack,
    this.onFullscreen,
  });

  final String title;

  /// Words for how many are playing, or null while that is not known.
  final String? playing;
  final bool fullscreen;
  final VoidCallback onBack;

  /// Null when this page has no view to enlarge, such as the browser hand-off.
  final VoidCallback? onFullscreen;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.s8,
        vertical: AppSpacing.s4,
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border(bottom: BorderSide(color: tokens.borderSubtle)),
      ),
      child: Row(
        children: [
          AppIconButton(
            icon: AppIcons.back,
            semanticLabel: 'Back',
            tooltip: 'Back',
            onPressed: onBack,
          ),
          const SizedBox(width: AppSpacing.s8),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppText.ui.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
          ),
          if (playing case final words?) ...[
            Icon(
              AppIcons.playing,
              size: AppSizes.icon16,
              color: tokens.textSecondary,
            ),
            const SizedBox(width: AppSpacing.s4),
            Text(
              words,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
            const SizedBox(width: AppSpacing.s8),
          ],
          if (onFullscreen != null)
            AppIconButton(
              icon: fullscreen ? AppIcons.collapse : AppIcons.expand,
              semanticLabel: fullscreen ? 'Leave full screen' : 'Full screen',
              tooltip: fullscreen ? 'Leave full screen' : 'Full screen',
              onPressed: onFullscreen,
            ),
        ],
      ),
    );
  }
}
