// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// "This device, or all devices", asked before a Space on the list goes (decision 0174).
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

/// Null when the person backed out, otherwise whether it goes everywhere.
Future<bool?> askWhereToRemove(
  BuildContext context, {
  required String name,
  required bool signedIn,
}) => showAppSheet<bool>(
  context,
  builder: (context) => _RemoveSpaceSheet(name: name, signedIn: signedIn),
);

class _RemoveSpaceSheet extends StatelessWidget {
  const _RemoveSpaceSheet({required this.name, required this.signedIn});

  final String name;

  /// Whether this device is signed in to it, so removing it signs out.
  final bool signedIn;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s16,
      0,
      AppSpacing.s16,
      AppSpacing.s16,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppSheetHeader(
          signedIn ? 'Sign out of $name?' : 'Remove $name?',
          caption: signedIn
              ? 'Your other devices stay signed in unless you pick all devices.'
              : 'Your account there stays. You can sign in again any time.',
          padding: const EdgeInsets.only(bottom: AppSpacing.s16),
        ),
        AppButton(
          label: 'On this device',
          variant: AppButtonVariant.secondary,
          onPressed: () => Navigator.of(context).pop(false),
        ),
        const SizedBox(height: AppSpacing.s8),
        AppButton(
          label: 'On all devices',
          variant: AppButtonVariant.danger,
          onPressed: () => Navigator.of(context).pop(true),
        ),
        const SizedBox(height: AppSpacing.s8),
        AppButton(
          label: 'Cancel',
          variant: AppButtonVariant.ghost,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    ),
  );
}
