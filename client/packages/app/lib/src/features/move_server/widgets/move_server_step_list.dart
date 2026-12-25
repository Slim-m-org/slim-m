// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Every step of a copy, with what is done, what goes on and what is to come.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server_steps.dart';

class MoveServerSteps extends StatelessWidget {
  const MoveServerSteps(this.import, {super.key});

  final api.DiscordImport import;

  @override
  Widget build(BuildContext context) {
    final now = stepOf(import);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: SettingsRowMetrics.of(context).inset,
        vertical: AppSpacing.s12,
      ),
      child: Column(
        spacing: AppSpacing.s12,
        children: [
          for (final step in stepsOf(import))
            _StepLine(
              step,
              place: step.index.compareTo(now.index),
              count: stepCount(
                step,
                import.progress,
                isDone: step.index < now.index,
              ),
            ),
        ],
      ),
    );
  }
}

class _StepLine extends StatelessWidget {
  const _StepLine(this.step, {required this.place, required this.count});

  final MoveStep step;

  /// Negative when it is done, 0 when it goes on, positive when it is to come.
  final int place;
  final String? count;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final isNow = place == 0;
    final quiet = AppText.caption.copyWith(color: tokens.textSecondary);
    return Semantics(
      container: true,
      label: [
        step.title,
        place < 0
            ? 'done'
            : isNow
            ? 'now'
            : 'to come',
        ?count,
      ].join(', '),
      child: ExcludeSemantics(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: AppSpacing.s12,
          children: [
            Icon(
              place < 0
                  ? AppIcons.allPassed
                  : isNow
                  ? AppIcons.radioMark.on
                  : AppIcons.radioMark.off,
              size: AppSizes.icon20,
              color: place > 0 ? tokens.textSecondary : tokens.accent,
            ),
            Expanded(
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppSpacing.s12,
                children: [
                  Text(
                    step.title,
                    style: AppText.ui.copyWith(
                      color: place > 0
                          ? tokens.textSecondary
                          : tokens.textPrimary,
                      fontWeight: isNow ? AppWeights.semi : null,
                    ),
                  ),
                  if (count case final count?) Text(count, style: quiet),
                  if (isNow)
                    SizedBox(
                      width: double.infinity,
                      child: Text(step.detail, style: quiet),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
