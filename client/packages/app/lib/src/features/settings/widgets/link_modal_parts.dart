// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The numbered step and the progress line of the link dialog.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

class LinkStep extends StatelessWidget {
  const LinkStep(
    this.number,
    this.text, {
    super.key,
    this.action,
    this.failed = false,
  });

  final int number;
  final String text;
  final Widget? action;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final style = AppText.body.copyWith(color: tokens.textPrimary);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.s8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: AppSizes.icon20,
            child: Text('$number.', style: style),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  text,
                  style: failed
                      ? style.copyWith(color: tokens.dangerText)
                      : style,
                ),
                if (action case final action?) ...[
                  const SizedBox(height: AppSpacing.s4),
                  action,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class LinkProgress extends StatelessWidget {
  const LinkProgress(this.text, {super.key, this.busy = false});

  final String text;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.s16),
            child: busy
                ? const LinearProgressIndicator()
                : Icon(AppIcons.check, color: tokens.accent),
          ),
          Text(
            text,
            textAlign: TextAlign.center,
            style: AppText.body.copyWith(color: tokens.textPrimary),
          ),
        ],
      ),
    );
  }
}
