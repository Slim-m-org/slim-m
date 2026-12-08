// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone card's "Measure CPU" row: what each noise suppression level costs on this machine.
///
/// Nothing runs until the button is pressed: it switches the live microphone chain for a few seconds.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_result_inset.dart';
import '../providers/noise_cost.dart';
import '../providers/noise_suppression.dart';

/// What a level adds over Standard, as the line a result shows.
String noiseCostLine(NoiseSuppressionChoice level, double added) {
  final percent = (added * 100).round();
  final cost = percent < 1 ? 'under 1% of a core' : 'about $percent% of a core';
  return '${noiseSuppressionName(level)}: $cost';
}

/// The levels above Standard with what each adds over it, once every level was read.
List<String> noiseCostLines(Map<NoiseSuppressionChoice, double> shares) {
  final base = shares[NoiseSuppressionChoice.standard];
  if (base == null) return const [];
  return [
    for (final level in noiseCostLevels(strongest: true).skip(1))
      if (shares[level] case final share?) noiseCostLine(level, share - base),
  ];
}

class NoiseCostRow extends ConsumerWidget {
  const NoiseCostRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(noiseCostReadyProvider) &&
        ref.watch(noiseCostProvider).measuring == null) {
      return const SizedBox.shrink();
    }
    final cost = ref.watch(noiseCostProvider);
    final measuring = cost.measuring != null;
    final lines = noiseCostLines(cost.shares);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsDetailRow(
          icon: AppIcons.performance,
          title: 'Suppression cost',
          detail: 'What each level adds on this computer.',
          error: cost.failed ? 'The measurement stopped. Try again.' : null,
          trailing: AppButton(
            size: AppButtonSize.sm,
            label: measuring
                ? 'Measuring...'
                : lines.isEmpty
                ? 'Measure'
                : 'Measure again',
            onPressed: measuring
                ? null
                : ref.read(noiseCostProvider.notifier).measure,
          ),
        ),
        if (!measuring && lines.isNotEmpty)
          for (final line in lines) _Line(line),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SettingsResultInset(
      child: Text(
        text,
        style: AppText.caption.copyWith(color: tokens.textSecondary),
      ),
    );
  }
}
