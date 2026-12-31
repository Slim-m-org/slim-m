// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Stateless pieces of the sign-in form, split from `sign_in_screen.dart` for
/// its size ceiling: the address field, the notices above the credentials, and
/// the error that belongs to no field.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/labeled_field.dart';
import '../../../widgets/server_notice.dart';
import 'sign_in_invite_notice.dart';
import 'sign_in_wording.dart';

/// Puts the keyboard away and brings the top of a form that just changed back into view.
void showFromTop(GlobalKey top) {
  FocusManager.instance.primaryFocus?.unfocus();
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final context = top.currentContext;
    if (context == null || !context.mounted) return;
    unawaited(
      Scrollable.ensureVisible(
        context,
        duration: AppMotion.reduced(context, AppMotion.base),
      ),
    );
  });
}

/// The Space's address, shown for every server but the compiled-in official one.
class SignInServerField extends StatelessWidget {
  const SignInServerField({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onChanged,
    this.error,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final ValueChanged<String> onChanged;
  final String? error;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.s8),
    child: LabeledField(
      label: 'Space address',
      child: AppInput(
        controller: controller,
        focusNode: focusNode,
        placeholder: 'your-server-address.com',
        mono: true,
        errorText: error,
        keyboardType: TextInputType.url,
        autocorrect: false,
        semanticLabel: 'Space address',
        onChanged: onChanged,
      ),
    ),
  );
}

/// What is worth knowing before the credentials: an invite may be needed, the
/// typed name has no account yet, what joining this server means, or this Space
/// cannot send push.
class SignInNotices extends StatelessWidget {
  const SignInNotices({
    super.key,
    required this.probed,
    required this.creatingAccount,
    this.noAccountNamed,
    this.push = true,
    this.space,
    this.choosePassword = false,
  });

  /// What the server said about itself, or null while it has not.
  final Version? probed;
  final bool creatingAccount;

  /// The username the server said has no account, while the create step is open.
  final String? noAccountNamed;

  /// Whether to say that push is missing; somebody invited has nothing to choose by it.
  final bool push;

  /// What the notice about an unknown name calls this Space.
  final String? space;

  /// See [NoAccountNotice.choosePassword].
  final bool choosePassword;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (probed case final version? when creatingAccount)
        InviteRequiredNotice(version: version),
      if (noAccountNamed case final name? when creatingAccount)
        NoAccountNotice(
          username: name,
          space: space,
          choosePassword: choosePassword,
        ),
      if (creatingAccount)
        for (final warning in serverWarningsFor(probed))
          ServerNotice(icon: warning.icon, message: warning.message),
      // Somebody else runs a managed server, so nothing about push is anyone's to act on here.
      if (push &&
          probed?.pushEnabled == false &&
          probed?.pushPending != true &&
          probed?.managed != true)
        const ServerNotice(
          icon: AppIcons.notificationsOff,
          message:
              'This Space cannot send push notifications. '
              'Phones see new messages while the app is open.',
        ),
    ],
  );
}

/// Every warning that applies to joining [version]'s server, in reading order.
List<ServerWarning> serverWarningsFor(Version? version) => [
  if (version != null) ...[
    ?safetyWarning(version),
    if (version.claimed == false)
      const ServerWarning(
        AppIcons.invite,
        "The first account becomes this Space's administrator.",
      ),
  ],
];

/// What using an invite agrees to, said where the button is.
class JoinTermsLine extends StatelessWidget {
  const JoinTermsLine({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.s16),
    child: Text(
      'By joining, you accept the terms of use for this Space.',
      style: AppText.caption.copyWith(
        color: Theme.of(context).extension<AppTokens>()!.textSecondary,
      ),
    ),
  );
}

/// A failure that belongs to no one field, announced as it appears.
class SignInFormError extends StatelessWidget {
  const SignInFormError({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s16),
      child: Semantics(
        liveRegion: true,
        child: Text(
          message,
          style: AppText.caption.copyWith(color: tokens.dangerText),
        ),
      ),
    );
  }
}
