// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The bottom of the sign-in form: the one button that moves the stage on, and
/// the ways out from under it.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import 'sign_in_alternatives.dart';

class SignInActions extends StatelessWidget {
  const SignInActions({
    super.key,
    required this.label,
    required this.busy,
    required this.onPressed,
    required this.creatingAccount,
    required this.onToggleCreating,
    required this.onUseDifferentSpace,
    this.onFullAccount,
    this.canCreate = true,
  });

  final String label;
  final bool busy;
  final VoidCallback onPressed;
  final bool creatingAccount;
  final VoidCallback onToggleCreating;
  final VoidCallback onUseDifferentSpace;

  /// Set while a trial account is the offer, to take the full one instead.
  final VoidCallback? onFullAccount;

  /// See [SignInAlternatives.canCreate].
  final bool canCreate;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const SizedBox(height: AppSpacing.s24),
      AppButton(
        label: label,
        variant: AppButtonVariant.primary,
        size: AppButtonSize.lg,
        full: true,
        busy: busy,
        onPressed: onPressed,
      ),
      const SizedBox(height: AppSpacing.s12),
      // Alternatives to the action above, not a list under it.
      SignInAlternatives(
        creatingAccount: creatingAccount,
        busy: busy,
        onToggleCreating: onToggleCreating,
        onUseDifferentSpace: onUseDifferentSpace,
        onFullAccount: onFullAccount,
        canCreate: canCreate,
      ),
    ],
  );
}
