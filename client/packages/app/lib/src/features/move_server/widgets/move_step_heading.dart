// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The heading of the step a move into this Space is at.
library;

import 'package:flutter/material.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/move_step.dart';

class MoveStepHeading extends StatelessWidget {
  const MoveStepHeading(this.now, {super.key});

  final MoveStepNow now;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: AppSpacing.s4,
        children: [
          Semantics(
            header: true,
            liveRegion: true,
            child: Text(
              now.title,
              style: AppText.heading.copyWith(
                color: tokens.textPrimary,
                fontWeight: AppWeights.semi,
              ),
            ),
          ),
          if (now.detail case final detail?)
            Text(
              detail,
              style: AppText.ui.copyWith(color: tokens.textSecondary),
            ),
        ],
      ),
    );
  }
}

/// The button a step is about, with what comes after it underneath.
class MoveStepButton extends StatelessWidget {
  const MoveStepButton({super.key, required this.button, this.caption});

  final Widget button;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: AppSpacing.s8,
        children: [
          button,
          if (caption case final caption?)
            Text(
              caption,
              textAlign: TextAlign.center,
              style: AppText.caption.copyWith(color: tokens.textSecondary),
            ),
        ],
      ),
    );
  }
}

/// A quiet way past a step or back out of it.
class MoveStepWayOut extends StatelessWidget {
  const MoveStepWayOut(this.label, {super.key, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.s12),
    child: Center(
      child: AppButton(
        label: label,
        variant: AppButtonVariant.ghost,
        disabled: onPressed == null,
        onPressed: onPressed,
      ),
    ),
  );
}
