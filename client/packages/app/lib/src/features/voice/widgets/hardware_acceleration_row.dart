// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Video quality row that lets the GPU encode outgoing video.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_rtc/rtc.dart' show HardwareAcceleration;

import '../../settings/widgets/settings_toggle_row.dart';
import '../providers/encoder_verdict.dart';
import '../providers/voice_settings_controller.dart';

class HardwareAccelerationRow extends ConsumerWidget {
  const HardwareAccelerationRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final value = ref.watch(
      voiceSettingsControllerProvider.select((s) => s.hardwareAcceleration),
    );
    final silent = ref.watch(distrustedEncoderProvider);
    final auto = value == HardwareAcceleration.auto;
    return SettingsToggleRow(
      label: 'Hardware acceleration',
      description: auto && silent != null
          ? 'Not used on this device: $silent sent no video. '
                'Turn it off and on to try again.'
          : 'Use the GPU to encode your video when it can.',
      value: value == HardwareAcceleration.auto,
      semanticLabel: 'Use hardware acceleration for outgoing video',
      onChanged: (on) => ref
          .read(voiceSettingsControllerProvider.notifier)
          .setHardwareAcceleration(
            on ? HardwareAcceleration.auto : HardwareAcceleration.off,
          ),
    );
  }
}
