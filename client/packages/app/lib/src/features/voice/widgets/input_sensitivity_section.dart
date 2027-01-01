// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The microphone card where the host gates the input natively: the level
/// meter with the gate threshold as its line, and the loud-sound toggle.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import 'input_level_meter.dart';
import 'mic_preview_hold.dart';
import 'mic_trouble_notice.dart';

import 'package:slimm_rtc/rtc.dart';

import '../providers/noise_suppression.dart';
import '../providers/mic_preview.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_flags.dart';
import '../providers/voice_settings_controller.dart';
import '../../settings/widgets/settings_toggle_row.dart';

class InputSensitivityMeter extends ConsumerWidget {
  const InputSensitivityMeter({super.key, this.compact = false});

  /// Just the bar, with no card padding, for the call menu's microphone row.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final manual = ref.watch(
      voiceSettingsControllerProvider.select((s) => s.inputThresholdDb),
    );
    final auto = ref.watch(
      voiceSettingsControllerProvider.select((s) => s.inputThresholdAuto),
    );
    final flags = ref.watch(voiceFlagsProvider);
    final inCall = flags.state == VoiceSessionState.connected;
    final live = inCall
        ? ref.watch(autoInputThresholdProvider).valueOrNull
        : ref.watch(previewAutoThresholdProvider).valueOrNull;
    final threshold = auto ? (live ?? manual) : manual;
    final gate = ref.watch(inputGateReadingProvider).valueOrNull;
    // An unmeasured reading is a placeholder, not silence.
    final reading = gate?.measured == true ? gate : null;
    final preview = inCall ? null : ref.watch(micMeterProvider);
    final level = inCall ? reading?.levelDb : preview?.levelDb;
    final voice = inCall ? reading?.voice : preview?.voice;
    final studio = ref.watch(studioMicrophoneProvider);
    final status = switch ((inCall && !flags.microphoneEnabled, level, voice)) {
      (true, _, _) => InputLevelStatus.muted,
      (_, null, _) => InputLevelStatus.waiting,
      // Nothing is silenced under Studio, wherever the line is.
      _ when studio => InputLevelStatus.sending,
      (_, _, true) => InputLevelStatus.sending,
      (_, final db?, _) when db >= threshold => InputLevelStatus.notVoice,
      _ => InputLevelStatus.notSent,
    };
    return MicPreviewHold(
      tapPadding: compact
          ? const EdgeInsets.only(top: AppSpacing.s8)
          : const EdgeInsets.fromLTRB(
              AppSpacing.s16,
              0,
              AppSpacing.s16,
              AppSpacing.s16,
            ),
      child: Padding(
        padding: compact
            ? EdgeInsets.zero
            : const EdgeInsets.all(AppSpacing.s16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InputLevelMeter(
              key: inputLevelMeterKey,
              thresholdDb: threshold,
              levelDb: level,
              status: status,
              auto: auto,
              compact: compact,
              gated: !studio,
              onChanged: auto || studio
                  ? null
                  : (db) => ref
                        .read(voiceSettingsControllerProvider.notifier)
                        .setInputThreshold(db),
            ),
            if (preview?.status == MicPreviewStatus.unavailable)
              const MicTroubleNotice(
                padding: EdgeInsets.only(top: AppSpacing.s8),
              ),
          ],
        ),
      ),
    );
  }
}

/// Lets the gate follow the room's noise floor instead of the slider.
class AutoSensitivityToggle extends ConsumerWidget {
  const AutoSensitivityToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(
      voiceSettingsControllerProvider.select((s) => s.inputThresholdAuto),
    );
    final studio = ref.watch(studioMicrophoneProvider);
    return SettingsToggleRow(
      label: 'Automatic sensitivity',
      description: studio
          ? offWhileStudio
          : 'Follows the background noise in your room.',
      value: enabled && !studio,
      semanticLabel: 'Automatic sensitivity',
      onChanged: studio
          ? null
          : (value) => ref
                .read(voiceSettingsControllerProvider.notifier)
                .setInputThresholdAuto(value),
    );
  }
}

/// The compressor and limiter after the gate, on the same hosts.
class EvenOutLoudSoundsToggle extends ConsumerWidget {
  const EvenOutLoudSoundsToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled = ref.watch(
      voiceSettingsControllerProvider.select((s) => s.evenOutLoudSounds),
    );
    final studio = ref.watch(studioMicrophoneProvider);
    return SettingsToggleRow(
      label: 'Even out loud sounds',
      description: studio ? offWhileStudio : 'Softens shouts and sudden bangs.',
      value: enabled && !studio,
      semanticLabel: 'Even out loud sounds',
      onChanged: studio
          ? null
          : (value) => ref
                .read(voiceSettingsControllerProvider.notifier)
                .setEvenOutLoudSounds(value),
    );
  }
}

/// Whether this host's calls go through the native gate.
bool hostHasInputGate(WidgetRef ref) =>
    ref.read(voiceControllerProvider.notifier).input.supportsInputGate;
