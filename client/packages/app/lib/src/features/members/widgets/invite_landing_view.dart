// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What someone opening an invite sees: the landing card with Back and Join
/// under it. The join flow and the admin's "preview as a visitor" both draw
/// this, so the preview can never drift from the real thing.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'invite_landing_card.dart';

class InviteLandingView extends StatelessWidget {
  const InviteLandingView({
    super.key,
    required this.card,
    required this.onBack,
    this.onJoin,
    this.onTry,
    this.note,
    this.terms,
    this.actionsEnabled = true,
    this.fill = false,
  });

  final InviteLandingCard card;
  final VoidCallback onBack;

  /// Null draws Join disabled, as the preview does.
  final VoidCallback? onJoin;

  /// Offers a trial account as the main action, which Join then follows as
  /// the way to a full one; null when the invite allows no trial.
  final VoidCallback? onTry;

  /// A line under the card, such as the preview's own explanation.
  final String? note;

  /// What joining asks the visitor to accept, drawn just above the actions.
  final Widget? terms;

  /// False holds Join and Try it now disabled, such as until [terms] is accepted.
  final bool actionsEnabled;

  /// Fills a full-screen page: the card takes the height above and the actions sit at its foot.
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final note = this.note;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.s16),
      child: Column(
        mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            fit: fill ? FlexFit.tight : FlexFit.loose,
            child: SingleChildScrollView(child: card),
          ),
          if (note != null) ...[
            const SizedBox(height: AppSpacing.s8),
            Text(
              note,
              textAlign: TextAlign.center,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
          ],
          if (terms case final terms?) ...[
            const SizedBox(height: AppSpacing.s12),
            terms,
          ],
          const SizedBox(height: AppSpacing.s16),
          if (onTry case final onTry?) ...[
            AppButton(
              label: 'Try it now',
              variant: AppButtonVariant.primary,
              full: true,
              disabled: !actionsEnabled,
              onPressed: onTry,
            ),
            const SizedBox(height: AppSpacing.s8),
            AppButton(
              label: 'Create a full account',
              variant: AppButtonVariant.secondary,
              full: true,
              disabled: !actionsEnabled || onJoin == null,
              onPressed: onJoin,
            ),
            AppButton(
              label: 'Back',
              variant: AppButtonVariant.ghost,
              full: true,
              onPressed: onBack,
            ),
          ] else
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    label: 'Back',
                    variant: AppButtonVariant.ghost,
                    onPressed: onBack,
                  ),
                ),
                const SizedBox(width: AppSpacing.s8),
                Expanded(
                  child: AppButton(
                    label: 'Join',
                    variant: AppButtonVariant.primary,
                    disabled: !actionsEnabled || onJoin == null,
                    onPressed: onJoin,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
