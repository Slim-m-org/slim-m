// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The top of the sign-in form: what it is for, and where it is about to
/// connect. Split from `sign_in_screen.dart` for its size ceiling.
///
/// Every state names the destination: the identity chip once the server has
/// answered, a quieter line naming the host until then, and, for the
/// official Space whose address field is collapsed, why the server could not
/// be used, since there is no field for that to sit under.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../widgets/server_identity_chip.dart';

class SignInDestination extends StatelessWidget {
  const SignInDestination({
    super.key,
    required this.title,
    required this.host,
    required this.version,
    required this.status,
    this.error,
    this.errorAction,
    this.invitedTo,
    this.line,
  });

  final String title;
  final String host;

  /// What the server said about itself, or null while it has not.
  final Version? version;
  final ServerIdentityStatus status;

  /// Why the server cannot be used, when no address field shows it.
  final String? error;

  /// What can be done about [error]; nothing comes between the two.
  final Widget? errorAction;

  /// The Space an invite is for, drawn above the title in the chip's place.
  final Widget? invitedTo;

  /// One short line under the title.
  final String? line;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final error = this.error;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (invitedTo case final card?) ...[
          card,
          const SizedBox(height: AppSpacing.s24),
        ],
        Text(
          title,
          style: AppText.title.copyWith(
            color: tokens.textPrimary,
            fontWeight: AppWeights.semi,
          ),
        ),
        if (line case final line?) ...[
          const SizedBox(height: AppSpacing.s4),
          Text(line, style: AppText.ui.copyWith(color: tokens.textSecondary)),
        ],
        const SizedBox(height: AppSpacing.s8),
        if (invitedTo != null)
          const SizedBox.shrink()
        else if (version case final version?)
          ServerIdentityChip(
            spaceName: version.displayName,
            host: host,
            status: status,
          )
        else
          ServerIdentityPlaceholder(host: host),
        if (error != null) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              style: AppText.caption.copyWith(color: tokens.dangerText),
            ),
          ),
          ?errorAction,
          const SizedBox(height: AppSpacing.s16),
        ],
      ],
    );
  }
}
