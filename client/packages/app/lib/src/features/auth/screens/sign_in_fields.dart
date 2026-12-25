// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The middle of the sign-in form: what to know before joining, the invite
/// step, the account fields, and the failure that belongs to none of them.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../widgets/sign_in_credential_fields.dart';
import '../widgets/sign_in_error.dart';
import 'sign_in_form_parts.dart';
import 'sign_in_join_steps.dart';

class SignInFields extends StatelessWidget {
  const SignInFields({
    super.key,
    required this.invite,
    required this.server,
    required this.probed,
    required this.creatingAccount,
    required this.busy,
    required this.noAccountNamed,
    required this.invited,
    required this.onInviteChanged,
    required this.onInviteSubmit,
    required this.showAccount,
    required this.username,
    required this.password,
    required this.confirmPassword,
    required this.trial,
    required this.usernameInvalid,
    required this.errorFor,
    required this.onSubmit,
    required this.onEdited,
    required this.onRecoverAccount,
  });

  final HeldInvite invite;
  final Uri? server;
  final Version? probed;
  final bool creatingAccount;
  final bool busy;
  final String? noAccountNamed;

  /// Whether they came with an invite.
  final bool invited;
  final ValueChanged<String> onInviteChanged;
  final VoidCallback onInviteSubmit;

  /// Whether the join has reached the account step.
  final bool showAccount;
  final TextEditingController username;
  final TextEditingController password;
  final TextEditingController confirmPassword;
  final bool trial;
  final bool usernameInvalid;
  final String? Function(SignInErrorField field) errorFor;
  final VoidCallback onSubmit;
  final VoidCallback onEdited;
  final VoidCallback onRecoverAccount;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SignInNotices(
        probed: probed,
        creatingAccount: creatingAccount,
        noAccountNamed: noAccountNamed,
        invited: invited,
      ),
      // Each band brings its own gap, so a step not yet open leaves none behind.
      InviteCodeField(
        invite: invite,
        server: server,
        probed: probed,
        creatingAccount: creatingAccount,
        busy: busy,
        error: errorFor(SignInErrorField.invite),
        onChanged: onInviteChanged,
        onSubmit: onInviteSubmit,
      ),
      AppRevealBand(
        child: showAccount
            ? Padding(
                padding: const EdgeInsets.only(top: AppSpacing.s16),
                child: SignInCredentialFields(
                  username: username,
                  password: password,
                  confirmPassword: confirmPassword,
                  creatingAccount: creatingAccount,
                  trial: trial,
                  usernameInvalid: usernameInvalid,
                  busy: busy,
                  errorFor: errorFor,
                  onSubmit: onSubmit,
                  onEdited: onEdited,
                  onRecoverAccount: onRecoverAccount,
                ),
              )
            : null,
      ),
      if (errorFor(SignInErrorField.form) case final formError?)
        SignInFormError(message: formError),
    ],
  );
}
