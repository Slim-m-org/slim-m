// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a failed sign-in or recovery is explained, and the sign-in screen's
/// reset-code flow.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../../providers/providers.dart';
import '../../../providers/toasts.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../providers/browser_reach.dart';
import '../widgets/server_identity_confirmation.dart';
import '../widgets/sign_in_error.dart';
import '../widgets/lost_password_sheet.dart';
import 'reset_password_sheet.dart';
import 'sign_in_wording.dart' show unnamedSpace;

/// [knownUsername] is set once the server has said that account exists.
Future<(SignInErrorField, String)> explainSignInAttempt(
  WidgetRef ref,
  Object error,
  Uri? server, {
  String? knownUsername,
}) async => switch (error) {
  UnauthorizedException() when knownUsername != null => wrongPasswordFor(
    knownUsername,
  ),
  UnauthorizedException() => signInErrorFor(error),
  ApiException() => await explainAttemptFailure(ref, error, server),
  _ => unexpectedSignInError(),
};

Future<(SignInErrorField, String)> explainAttemptFailure(
  WidgetRef ref,
  ApiException e,
  Uri? server,
) => explainSignInFailure(
  e,
  server: server,
  reach: ref.read(browserReachProbeProvider),
  knownSpace: pinnedIdentityCheck(ref.read(keyStoreProvider)),
  offline: !ref.read(browserOnlineProvider)(),
);

/// Asks whether it is the owner who lost their password, whom the host lets in at [ownerResetUrl]; everybody else
/// goes on to the code an admin gives. Answers false when nobody chose.
Future<bool> _asksForCode(
  BuildContext context,
  String ownerResetUrl,
  ExternalUrlLauncher launcher,
) async {
  final isMine = await showLostPasswordSheet(context);
  if (isMine ?? false) {
    await openExternalHttpUrl(ownerResetUrl, launcher: launcher);
  }
  return isMine == false;
}

/// Confirms identity the way a sign-in does and hands back no session, hence
/// "sign in" rather than signing them in. Returns the password that was set, or
/// what to show when it failed.
Future<({String? password, (SignInErrorField, String)? error})> recoverAccount(
  BuildContext context,
  WidgetRef ref,
  Uri? target, {
  String space = unnamedSpace,
  String? ownerResetUrl,
  String? code,
}) async {
  final toasts = ref.read(toastsProvider.notifier);
  final launcher = ref.read(externalUrlLauncherProvider);
  if (ownerResetUrl != null) {
    if (!await _asksForCode(context, ownerResetUrl, launcher)) {
      return (password: null, error: null);
    }
    if (!context.mounted) return (password: null, error: null);
  }
  try {
    final done = await startAccountRecovery(
      context,
      ref,
      target,
      space: space,
      code: code,
    );
    final password = done?.password;
    if (password != null && context.mounted) {
      toasts.show(
        'Password set. Sign in with your new password.',
        severity: AppToastSeverity.success,
      );
    }
    return (password: password, error: null);
  } on ApiException catch (e, stack) {
    reportFailure(LogTag.auth, 'recover the account', e, stack);
    if (!context.mounted) return (password: null, error: null);
    return (password: null, error: await explainAttemptFailure(ref, e, target));
  }
}
