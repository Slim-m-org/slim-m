// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The floating bar a settings pane shows while it holds unsaved edits: the
/// role Permissions tab and the channel permissions grid batch the same way.
/// In a modal it docks to the bottom edge as a footer instead (`SaveFooterScope`).
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class SettingsSaveBar extends StatelessWidget {
  const SettingsSaveBar({
    super.key,
    required this.changeCount,
    required this.saving,
    required this.onDiscard,
    required this.onSave,
    this.docked = false,
  });

  /// A modal's footer: full width under a hairline, rather than a floating card.
  final bool docked;

  final int changeCount;
  final bool saving;
  final VoidCallback onDiscard;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return DecoratedBox(
      decoration: docked
          ? BoxDecoration(
              color: tokens.surfaceRaised,
              border: Border(top: BorderSide(color: tokens.borderSubtle)),
            )
          : BoxDecoration(
              color: tokens.surfaceBase,
              border: Border.all(color: tokens.borderSubtle),
              borderRadius: BorderRadius.circular(AppRadii.card),
              boxShadow: AppShadows.float,
            ),
      child: Padding(
        padding: docked
            ? const EdgeInsets.symmetric(
                horizontal: AppSpacing.s16,
                vertical: AppSpacing.s12,
              )
            : const EdgeInsets.fromLTRB(
                AppSpacing.s16,
                AppSpacing.s8,
                AppSpacing.s8,
                AppSpacing.s8,
              ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '$changeCount unsaved ${changeCount == 1 ? 'change' : 'changes'}',
                style: AppText.ui.copyWith(color: tokens.textPrimary),
              ),
            ),
            AppButton(
              label: 'Discard',
              variant: AppButtonVariant.ghost,
              size: AppButtonSize.sm,
              disabled: saving,
              onPressed: onDiscard,
            ),
            const SizedBox(width: AppSpacing.s8),
            AppButton(
              label: saving ? 'Saving...' : 'Save changes',
              variant: AppButtonVariant.primary,
              size: AppButtonSize.sm,
              disabled: saving,
              onPressed: onSave,
            ),
          ],
        ),
      ),
    );
  }
}

/// A card whose edits wait for one save: the bar stands under it only while
/// something changed, and a failed save stays there to read.
class SettingsDraftColumn extends StatelessWidget {
  const SettingsDraftColumn({
    super.key,
    required this.changeCount,
    required this.saving,
    required this.onDiscard,
    required this.onSave,
    required this.error,
    required this.onDismissError,
    required this.child,
  });

  final int changeCount;
  final bool saving;
  final VoidCallback onDiscard;
  final VoidCallback onSave;
  final String? error;
  final VoidCallback onDismissError;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      child,
      if (error case final message?) ...[
        const SizedBox(height: AppSpacing.s8),
        AppErrorState(message: message, onDismiss: onDismissError),
      ],
      if (changeCount > 0) ...[
        const SizedBox(height: AppSpacing.s8),
        SettingsSaveBar(
          changeCount: changeCount,
          saving: saving,
          onDiscard: onDiscard,
          onSave: onSave,
        ),
      ],
    ],
  );
}
