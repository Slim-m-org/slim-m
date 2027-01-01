// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Echo, gain and noise filters one by one, folded away in the microphone
/// card on a host with the native capture chain.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/noise_suppression.dart';
import '../providers/voice_processing.dart';
import '../../settings/widgets/settings_disclosure.dart';
import '../../settings/widgets/settings_toggle_row.dart';

class VoiceProcessingSection extends ConsumerWidget {
  const VoiceProcessingSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final processing = ref.watch(voiceProcessingProvider);
    final notifier = ref.read(voiceProcessingProvider.notifier);
    final studio = ref.watch(studioMicrophoneProvider);
    return SettingsDisclosure(
      title: 'Advanced',
      compact: true,
      children: [
        SettingsToggleRow(
          label: 'Echo cancellation',
          description: studio
              ? offWhileStudio
              : 'Keeps your speakers out of your mic.',
          value: processing.echoCancellation && !studio,
          semanticLabel: 'Echo cancellation',
          onChanged: studio
              ? null
              : (v) => notifier.set(processing.copyWith(echoCancellation: v)),
        ),
        SettingsToggleRow(
          label: 'Automatic gain',
          description: studio ? offWhileStudio : 'Lifts a quiet mic.',
          value: processing.autoGainControl && !studio,
          semanticLabel: 'Automatic gain',
          onChanged: studio
              ? null
              : (v) => notifier.set(processing.copyWith(autoGainControl: v)),
        ),
        SettingsToggleRow(
          label: 'Built-in noise suppression',
          description: studio
              ? offWhileStudio
              : 'Removes steady background noise.',
          value: processing.noiseSuppression && !studio,
          semanticLabel: 'Built-in noise suppression',
          onChanged: studio
              ? null
              : (v) => notifier.set(processing.copyWith(noiseSuppression: v)),
        ),
      ],
    );
  }
}
