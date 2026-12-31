// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who lost their password: the owner, whom the host of the Space can let back
/// in, or somebody an admin has to help.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// True for the owner, false for somebody with a reset code, null for neither.
Future<bool?> showLostPasswordSheet(BuildContext context) => showAppSheet<bool>(
  context,
  semanticLabel: 'Is this your Space?',
  builder: (context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.s16,
        0,
        AppSpacing.s16,
        AppSpacing.s16,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const AppSheetHeader(
              'Is this your Space?',
              caption: 'Then verify your identity in your browser.',
              padding: EdgeInsets.only(bottom: AppSpacing.s16),
            ),
            AppButton(
              label: 'Yes, it is mine',
              trailingIcon: AppIcons.externalLink,
              variant: AppButtonVariant.primary,
              size: AppButtonSize.lg,
              full: true,
              onPressed: () => dismissAppSheet(context, true),
            ),
            const SizedBox(height: AppSpacing.s20),
            Text(
              'Otherwise, ask an admin for a reset code.',
              style: AppText.ui.copyWith(color: tokens.textSecondary),
            ),
            const SizedBox(height: AppSpacing.s8),
            AppButton(
              label: 'I have a reset code',
              full: true,
              onPressed: () => dismissAppSheet(context, false),
            ),
          ],
        ),
      ),
    );
  },
);
