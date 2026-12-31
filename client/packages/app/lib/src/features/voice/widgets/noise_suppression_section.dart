// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Standard, Strong, Strongest or Studio, in the microphone card on a host
/// with the native capture chain.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/noise_suppression.dart';
import '../providers/strong_noise_status.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import '../../settings/widgets/settings_select_row.dart';

class NoiseSuppressionSection extends ConsumerWidget {
  const NoiseSuppressionSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spaceStrong = ref
        .watch(spaceStrongNoiseSuppressionProvider)
        .valueOrNull;
    final supported = ref.watch(strongestSupportedProvider);
    final studioSupported = ref.watch(studioSupportedProvider);
    final saved = ref.watch(noiseSuppressionProvider);
    final choice = saved.selectedFor(
      spaceStrong: spaceStrong,
      supported: supported,
    );
    final marked = NoiseSuppressionChoice.defaultFor(spaceStrong: spaceStrong);
    // Watched so the line goes away with the call.
    ref.watch(voiceFlagsProvider.select((f) => f.state));
    final waits = ref
        .read(voiceControllerProvider.notifier)
        .input
        .studioBitrateWaits(choice);
    final description = switch (choice) {
      NoiseSuppressionChoice.strongest =>
        'Strongest removes the most noise and uses more CPU.',
      NoiseSuppressionChoice.studio =>
        waits
            ? 'Use headphones. Full quality starts when you rejoin.'
            : 'Unprocessed microphone. Use headphones.',
      _ => 'Strong also removes keyboards, fans and room noise.',
    };
    final strongInactive = ref.watch(strongNoiseInactiveProvider);
    final name = choice == NoiseSuppressionChoice.strongest
        ? 'Strongest'
        : 'Strong';
    return SettingsSelectRow<NoiseSuppressionChoice>(
      label: 'Noise suppression',
      description: strongInactive
          ? "$name isn't running on this mic."
          : description,
      // Until the Space's default is known nothing is chosen, so picking the shown one is saved too.
      value: marked == null && saved == NoiseSuppressionChoice.spaceDefault
          ? saved
          : choice,
      unknownLabel: noiseSuppressionName(choice),
      choices: [
        for (final value in NoiseSuppressionChoice.offered(
          supported: supported,
          studioSupported: studioSupported,
        ))
          SettingsChoice(
            value: value,
            label: noiseSuppressionName(value),
            isDefault: value == marked,
          ),
      ],
      onChanged: (v) => ref
          .read(noiseSuppressionProvider.notifier)
          .set(v.savedFor(spaceStrong: spaceStrong)),
    );
  }
}
