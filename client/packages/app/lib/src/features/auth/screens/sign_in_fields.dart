// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The middle of the sign-in form: what to know before joining, the invite
/// step, the account fields, and the failure that belongs to none of them.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../members/providers/profile_copy_controller.dart';
import '../../members/widgets/profile_source_picker.dart';
import '../widgets/join_expectations.dart';
import '../widgets/sign_in_credential_fields.dart';
import '../widgets/sign_in_error.dart';
import 'sign_in_cursor.dart';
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
    required this.showsInvite,
    required this.onInviteChanged,
    required this.onInviteSubmit,
    required this.showAccount,
    required this.username,
    required this.password,
    required this.trial,
    required this.usernameInvalid,
    required this.errorFor,
    required this.onSubmit,
    required this.onEdited,
    required this.onRecoverAccount,
    required this.profileFrom,
    required this.onProfileFrom,
    required this.space,
    required this.choosePassword,
    this.wayOn,
    this.cursor,
  });

  final HeldInvite invite;
  final Uri? server;
  final Version? probed;
  final bool creatingAccount;
  final bool busy;
  final String? noAccountNamed;

  /// Whether an invite brought them, so using the form is joining this Space.
  final bool invited;

  /// Whether the invite's Space is drawn above, so its code needs no field.
  final bool showsInvite;
  final ValueChanged<String> onInviteChanged;
  final VoidCallback onInviteSubmit;

  /// Whether the join has reached the account step.
  final bool showAccount;
  final TextEditingController username;
  final TextEditingController password;
  final bool trial;
  final bool usernameInvalid;
  final String? Function(SignInErrorField field) errorFor;
  final VoidCallback onSubmit;
  final VoidCallback onEdited;
  final VoidCallback onRecoverAccount;

  /// The Space a new account's profile comes from; null starts fresh.
  final ProfileSource? profileFrom;
  final ValueChanged<ProfileSource?> onProfileFrom;

  /// What sentences call this Space.
  final String space;
  final Widget? wayOn;
  final SignInCursor? cursor;

  /// Whether the create step emptied the password, so the notice asks for one.
  final bool choosePassword;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SignInNotices(
        probed: probed,
        creatingAccount: creatingAccount,
        noAccountNamed: noAccountNamed,
        push: !showsInvite,
        space: space,
        choosePassword: choosePassword,
      ),
      // Each band brings its own gap, so a step not yet open leaves none behind.
      if (!showsInvite || errorFor(SignInErrorField.invite) != null)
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
      if (creatingAccount && showAccount && !trial)
        JoinProfileChoice(selected: profileFrom, onChanged: onProfileFrom),
      AppRevealBand(
        child: showAccount
            ? Padding(
                padding: const EdgeInsets.only(top: AppSpacing.s16),
                child: SignInCredentialFields(
                  username: username,
                  password: password,
                  creatingAccount: creatingAccount,
                  trial: trial,
                  usernameInvalid: usernameInvalid,
                  busy: busy,
                  errorFor: errorFor,
                  onSubmit: onSubmit,
                  onEdited: onEdited,
                  onRecoverAccount: onRecoverAccount,
                  wayOn: wayOn,
                  usernameFocus: cursor?.username,
                  passwordFocus: cursor?.password,
                ),
              )
            : null,
      ),
      if (probed?.joinChecks case final ahead?
          when creatingAccount && showAccount)
        JoinExpectations(ahead),
      if (invited && creatingAccount && showAccount) const JoinTermsLine(),
      if (errorFor(SignInErrorField.form) case final formError?)
        SignInFormError(message: formError),
    ],
  );
}
