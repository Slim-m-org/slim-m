// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Flutter bar above a web app's page: back to chat, its title, who is
/// playing, full screen and leaving the game. It lies outside the page's rectangle, so it is never covered.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../voice/widgets/call_people_strip.dart';

class WebAppHeader extends StatelessWidget {
  const WebAppHeader({
    super.key,
    required this.title,
    required this.playing,
    required this.fullscreen,
    required this.onBack,
    required this.onLeave,
    this.onFullscreen,
  });

  /// The narrowest window that fits the way out in full beside the title.
  static const double _wordsFrom = 520;

  final String title;

  /// Words for how many are playing, or null while that is not known.
  final String? playing;
  final bool fullscreen;

  /// Makes the game a small window and goes back to where the player came from.
  final VoidCallback onBack;

  /// Closes the game.
  final VoidCallback onLeave;

  /// Null when this page has no view to enlarge, such as the browser hand-off.
  final VoidCallback? onFullscreen;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final narrow = MediaQuery.sizeOf(context).width < _wordsFrom;
    return Container(
      key: const Key('web-app-header'),
      height: AppSizes.rowTouch,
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
          // Worded, as an arrow alone did not read as the way out of a game.
          AppButton(
            label: narrow ? 'Back' : 'Back to chat',
            icon: AppIcons.back,
            size: AppButtonSize.sm,
            variant: AppButtonVariant.secondary,
            onPressed: onBack,
          ),
          const SizedBox(width: AppSpacing.s8),
          // In the bar itself, so nothing is ever drawn over the game's page.
          Expanded(
            child: FullscreenHeaderTitle(
              noticeInline: true,
              title: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.ui.copyWith(
                  color: tokens.textPrimary,
                  fontWeight: AppWeights.semi,
                ),
              ),
            ),
          ),
          if (playing case final words? when !narrow) ...[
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
          if (narrow)
            AppIconButton(
              icon: AppIcons.signOut,
              semanticLabel: 'Leave game',
              tooltip: 'Leave game',
              onPressed: onLeave,
            )
          else
            AppButton(
              label: 'Leave game',
              icon: AppIcons.signOut,
              size: AppButtonSize.sm,
              variant: AppButtonVariant.secondary,
              onPressed: onLeave,
            ),
        ],
      ),
    );
  }
}
