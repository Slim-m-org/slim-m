// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The two ways out from under the sign-in button: the other mode of this
/// form, and a different Space.
///
/// The way to creating an account is always here, though the one form finds
/// it for a name with no account (decision 0130): a newcomer looks for it,
/// and a button that waited on the server's answer moved the form under them.
///
/// Split from `sign_in_screen.dart` for the size ceiling. They read as
/// alternatives to the action above rather than a list under it, which is why
/// they share one [Wrap]. "Forgot password?" lives under the password
/// instead, because it is about that field and not a way out of the screen.
///
/// While adding a second Space the way back is "Use a different Space", whose
/// picker keeps the Cancel; a third button here crowded the row.
///
/// A Space is one deployment, so to a user "server" and "Space" are the same
/// thing. One action leads to the onboarding choice, which already offers an
/// invite, an address, or the official Space - the two routes differ only in
/// what you hold, never in where you are going.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class SignInAlternatives extends StatelessWidget {
  const SignInAlternatives({
    super.key,
    required this.creatingAccount,
    required this.busy,
    required this.onToggleCreating,
    required this.onUseDifferentSpace,
    this.onFullAccount,
    this.canCreate = true,
    this.toggleLabel,
    this.showsToggle = true,
  });

  final bool creatingAccount;
  final bool busy;

  /// False on a read only Space, which takes no new account.
  final bool canCreate;
  final VoidCallback onToggleCreating;

  /// Words the toggle where the plain ones would not do.
  final String? toggleLabel;

  /// False where creating has a button of its own above.
  final bool showsToggle;

  /// Once a Space is remembered this is the only way back to invite redemption.
  final VoidCallback onUseDifferentSpace;

  /// Set while a trial account is the offer, to take the full one instead.
  final VoidCallback? onFullAccount;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.center,
    spacing: AppSpacing.s8,
    runSpacing: AppSpacing.s4,
    children: [
      if (canCreate && onFullAccount != null)
        AppButton(
          label: 'Create a full account',
          variant: AppButtonVariant.ghost,
          wrapLabel: true,
          disabled: busy,
          onPressed: onFullAccount,
        ),
      if (canCreate && showsToggle)
        AppButton(
          label:
              toggleLabel ??
              (creatingAccount
                  ? 'I already have an account'
                  : 'Create an account instead'),
          variant: AppButtonVariant.ghost,
          wrapLabel: true,
          disabled: busy,
          onPressed: onToggleCreating,
        ),
      AppButton(
        label: 'Use a different Space',
        variant: AppButtonVariant.ghost,
        wrapLabel: true,
        disabled: busy,
        onPressed: onUseDifferentSpace,
      ),
    ],
  );
}
