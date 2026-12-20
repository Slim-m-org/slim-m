// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The running game on a compact width, where no floating window fits: a slim
/// bar to tap to return, and a way to leave the game.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class GameSlimBar extends StatelessWidget {
  const GameSlimBar({
    super.key,
    required this.title,
    required this.onOpen,
    required this.onLeave,
  });

  final String title;
  final VoidCallback onOpen;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.surfaceRaised,
        border: Border.all(color: tokens.borderStrong),
        borderRadius: BorderRadius.circular(AppRadii.card),
        boxShadow: AppShadows.canvasTile,
      ),
      child: SizedBox(
        height: AppSizes.rowTouch,
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                label: '$title is running. Return to it',
                excludeSemantics: true,
                onTap: onOpen,
                child: GestureDetector(
                  key: const Key('game-slim-bar-open'),
                  behavior: HitTestBehavior.opaque,
                  onTap: onOpen,
                  child: Row(
                    children: [
                      const SizedBox(width: AppSpacing.s12),
                      Icon(
                        AppIcons.playing,
                        size: AppSizes.icon16,
                        color: tokens.textSecondary,
                      ),
                      const SizedBox(width: AppSpacing.s8),
                      Expanded(
                        child: Text(
                          '$title is running',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.ui.copyWith(color: tokens.textPrimary),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            AppIconButton(
              icon: AppIcons.signOut,
              semanticLabel: 'Leave game',
              tooltip: 'Leave game',
              onPressed: onLeave,
            ),
            const SizedBox(width: AppSpacing.s4),
          ],
        ),
      ),
    );
  }
}
