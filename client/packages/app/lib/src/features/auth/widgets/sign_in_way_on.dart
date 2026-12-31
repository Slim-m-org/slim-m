// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What stands under a password that did not work at a Space never signed in
/// to: the likely reason, a new account, and the reset after it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/flush_quiet_button.dart';

class SignInWayOn extends StatefulWidget {
  const SignInWayOn({
    super.key,
    required this.createLabel,
    required this.busy,
    required this.onCreate,
    required this.onReset,
  });

  /// Null on a Space that takes no new accounts.
  final String? createLabel;
  final bool busy;
  final VoidCallback onCreate;
  final VoidCallback onReset;

  @override
  State<SignInWayOn> createState() => _SignInWayOnState();
}

class _SignInWayOnState extends State<SignInWayOn> {
  Timer? _again;

  /// Shown twice: once at once, and again when the band has finished opening.
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _show());
    _again = Timer(AppMotion.base * 2, _show);
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  void _show() {
    if (!mounted) return;
    unawaited(
      Scrollable.ensureVisible(
        context,
        duration: AppMotion.reduced(context, AppMotion.base),
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: Text(
              "An account from another Space doesn't work here.",
              style: AppText.ui.copyWith(color: tokens.textPrimary),
            ),
          ),
          const SizedBox(height: AppSpacing.s8),
          if (widget.createLabel case final label?) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: AppButton(
                label: label,
                wrapLabel: true,
                disabled: widget.busy,
                onPressed: widget.onCreate,
              ),
            ),
            const SizedBox(height: AppSpacing.s4),
          ],
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FlushQuietButton(
              label: 'Reset password',
              disabled: widget.busy,
              onPressed: widget.onReset,
            ),
          ),
        ],
      ),
    );
  }
}
