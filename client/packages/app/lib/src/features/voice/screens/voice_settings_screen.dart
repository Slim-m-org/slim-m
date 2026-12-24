// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Voice call preferences: microphone level, camera-on-join, screen share
/// quality and input/output device choice. Call sounds live under Notifications, soundboard sounds under Speaker, shortcuts under Desktop, or here in a browser.
///
/// The state these widgets read and write lives in
/// `providers/voice_settings_controller.dart`, split out once the
/// camera-on-join preference joined the other three.
library;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import '../widgets/mic_preview_hold.dart';
import 'package:slimm_rtc/rtc.dart';

import '../../settings/providers/listener_offered.dart';
import '../providers/mic_preview.dart';
import '../providers/voice_controller.dart';
import '../providers/other_audio_setting.dart';
import '../providers/soundboard_settings.dart';
import '../providers/voice_settings_controller.dart';
import '../widgets/audio_device_section.dart';
import '../widgets/mic_trouble_notice.dart';
import '../widgets/input_sensitivity_section.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_slider_row.dart';
import '../../settings/widgets/settings_toggle_row.dart';
import '../widgets/video_quality_sections.dart';
import '../widgets/voice_shortcuts_section.dart';
import '../widgets/noise_cost_row.dart';
import '../widgets/noise_suppression_section.dart';
import '../widgets/voice_processing_section.dart';

/// Everything about a call this device controls, as a pane body.
///
/// No scaffold of its own: it used to be a screen behind
/// `Routes.voiceSettings`, reached by one row inside personal settings, which
/// is a second route for a category rather than a category. It is the Calls
/// pane of [PersonalSettingsScreen] now, and the route is gone.
class VoiceSettingsBody extends StatelessWidget {
  const VoiceSettingsBody({super.key});

  @override
  Widget build(BuildContext context) => const Column(
    children: [
      _MicrophoneSection(),
      _SpeakerSection(),
      VideoQualitySection(),
      if (kIsWeb) VoiceShortcutsSection(),
    ],
  );
}

/// Said under the slider: it never changes what anyone else hears.
const sensitivityDescription = 'Only changes your own speaking ring.';

/// How readily the speaking indicator lights, over and above whatever the
/// SFU itself already decided; see `passesActivationThreshold` in the rtc
/// package for the exact floor. Not wired to the microphone's own capture -
/// checked against the pinned `livekit_client` 2.13.1 source before adding
/// this screen, and it exposes no adjustable noise-gate threshold at all,
/// only on/off capture toggles this client already leaves at their defaults.
class _SensitivitySection extends ConsumerWidget {
  const _SensitivitySection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(voiceSettingsControllerProvider);

    final tokens = Theme.of(context).extension<AppTokens>()!;
    return _FlushSliderBlock(
      slider: AppSlider(
        value: settings.voiceActivitySensitivity,
        ticks: const ['Strict', 'Moderate', 'Loose'],
        tickInset: _FlushSliderBlock.inset,
        semanticLabel: 'Voice activity sensitivity',
        onChanged: (value) => ref
            .read(voiceSettingsControllerProvider.notifier)
            .setVoiceActivitySensitivity(value),
      ),
      children: [
        Text(
          'Voice activity sensitivity',
          style: AppText.ui.copyWith(color: tokens.textPrimary),
        ),
        Text(
          sensitivityDescription,
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
      ],
    );
  }
}

/// Text at the card's inset with a slider under it whose track already starts in from the edge, so the track lines up with the text.
class _FlushSliderBlock extends StatelessWidget {
  const _FlushSliderBlock({required this.children, required this.slider});

  static const double inset = AppSpacing.s16;

  final List<Widget> children;
  final Widget slider;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: AppSpacing.s16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      spacing: AppSpacing.s8,
      children: [
        for (final child in children)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: inset),
            child: child,
          ),
        slider,
      ],
    ),
  );
}

/// A live level for the local microphone: the native gate's own reading on a
/// host that has one, otherwise the call's speaking flag as a two-level meter
/// in a call and the preview capture's measured level outside one.
class _MicrophoneSection extends ConsumerWidget {
  const _MicrophoneSection();

  static const _quietLevel = 6.0;
  static const _speakingLevel = 82.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final voice = ref.watch(voiceControllerProvider);
    final inCall = voice.state == VoiceSessionState.connected;

    VoiceParticipant? local;
    for (final p in voice.participants) {
      if (p.isLocal) {
        local = p;
        break;
      }
    }
    final preview = inCall ? null : ref.watch(micMeterProvider);
    final speaking = inCall && (local?.isSpeaking ?? false);
    final muted = inCall
        ? (local?.isMuted ?? true)
        : preview?.status != MicPreviewStatus.live;

    if (hostHasInputGate(ref)) {
      return const SettingsSectionCard(
        title: 'Microphone',
        children: [
          AudioDeviceSection(embedded: true, part: AudioDevicePart.microphone),
          InputSensitivityMeter(),
          AutoSensitivityToggle(),
          NoiseSuppressionSection(),
          NoiseCostRow(),
          EvenOutLoudSoundsToggle(),
          AudioDeviceSection(
            embedded: true,
            part: AudioDevicePart.microphoneOptions,
          ),
          VoiceProcessingSection(),
        ],
      );
    }

    return SettingsSectionCard(
      title: 'Microphone',
      children: [
        const AudioDeviceSection(
          embedded: true,
          part: AudioDevicePart.microphone,
        ),
        MicPreviewHold(
          child: _FlushSliderBlock(
            slider: TweenAnimationBuilder<double>(
              tween: Tween(
                end: preview == null
                    ? (speaking ? _speakingLevel : _quietLevel)
                    : preview.fraction * 100,
              ),
              duration: AppMotion.reduced(
                context,
                const Duration(milliseconds: 200),
              ),
              builder: (context, level, _) => AppSlider(
                tall: true,
                value: 0,
                onChanged: null,
                meter: level,
                muted: muted,
                semanticLabel: 'Microphone input level',
              ),
            ),
            children: [
              Text(
                'Input level',
                style: AppText.ui.copyWith(
                  color: Theme.of(context).extension<AppTokens>()!.textPrimary,
                ),
              ),
              if (preview?.status == MicPreviewStatus.unavailable)
                const MicTroubleNotice(padding: EdgeInsets.zero),
            ],
          ),
        ),
        const _SensitivitySection(),
        const AudioDeviceSection(
          embedded: true,
          part: AudioDevicePart.microphoneOptions,
        ),
      ],
    );
  }
}

class _SpeakerSection extends ConsumerWidget {
  const _SpeakerSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sounds = ref.watch(soundboardSoundsProvider);
    final volume = ref.watch(soundboardVolumeProvider);
    return SettingsSectionCard(
      title: 'Speaker',
      children: [
        const AudioDeviceSection(embedded: true, part: AudioDevicePart.speaker),
        SettingsToggleRow(
          label: 'Soundboard sounds',
          description: 'Hear clips people play in a call.',
          value: sounds,
          onChanged: (value) =>
              ref.read(soundboardSoundsProvider.notifier).setEnabled(value),
          semanticLabel: 'Hear soundboard clips played in a call',
        ),
        if (sounds)
          SettingsSliderRow(
            sliderKey: soundboardVolumeSliderKey,
            label: 'Soundboard volume',
            valueLabel: '${(volume * 100).round()}%',
            value: volume * 100,
            min: 0,
            max: 100,
            inline: true,
            onChanged: (v) =>
                ref.read(soundboardVolumeProvider.notifier).setVolume(v / 100),
          ),
        if (ref.watch(otherAudioSettingAvailableProvider))
          SettingsToggleRow(
            label: 'Keep other audio playing',
            description: 'Music gets quieter in a voice channel, not stopped.',
            value: ref.watch(letOtherAudioPlayProvider),
            semanticLabel: 'Keep other audio playing in voice channels',
            onChanged: ref.read(letOtherAudioPlayProvider.notifier).set,
          ),
        if (!ref.watch(listenerLeftOutProvider))
          SettingsToggleRow(
            label: 'Show captions',
            description: 'Turns captions on when a call is transcribed.',
            value: ref.watch(
              voiceSettingsControllerProvider.select((s) => s.showCaptions),
            ),
            semanticLabel: 'Show captions in transcribed calls',
            onChanged: ref
                .read(voiceSettingsControllerProvider.notifier)
                .setShowCaptions,
          ),
      ],
    );
  }
}

const soundboardVolumeSliderKey = Key('settings-soundboard-volume');
