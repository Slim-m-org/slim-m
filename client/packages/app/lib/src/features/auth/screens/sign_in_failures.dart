// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How a failed sign-in or recovery is explained, and the sign-in screen's
/// reset-code flow.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/providers.dart';
import '../../../providers/toasts.dart';
import '../providers/browser_reach.dart';
import '../widgets/server_identity_confirmation.dart';
import '../widgets/sign_in_error.dart';
import 'reset_password_sheet.dart';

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

/// Confirms identity the way a sign-in does and hands back no session, hence
/// "sign in" rather than signing them in. Returns what to show when it failed.
Future<(SignInErrorField, String)?> recoverAccount(
  BuildContext context,
  WidgetRef ref,
  Uri? target,
) async {
  final toasts = ref.read(toastsProvider.notifier);
  try {
    final done = await startAccountRecovery(context, ref, target);
    if (done == true && context.mounted) {
      toasts.show(
        'Password set. Sign in with your new password.',
        severity: AppToastSeverity.success,
      );
    }
    return null;
  } on ApiException catch (e, stack) {
    reportFailure(LogTag.auth, 'recover the account', e, stack);
    if (!context.mounted) return null;
    return explainAttemptFailure(ref, e, target);
  }
}
