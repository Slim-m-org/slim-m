// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Voice Settings' microphone and speaker pickers.
///
/// Each row lists real devices through `VoiceController.audioInputDevices`/
/// `audioOutputDevices` and refreshes on `VoiceController.audioDeviceChanges`
/// - a headset plugged in or removed - rather than only once on open.
///
/// A platform that cannot honour a live switch (mobile for the microphone,
/// web and iOS for the speaker; see `AudioDeviceSwitching`'s own doc
/// comments for why) gets a caption instead of a picker that would quietly
/// do nothing, matching this repo's rule against a dead control.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';
import 'package:slimm_platform/platform.dart' show isIOSHost, isWindowsHost;
import 'package:slimm_rtc/rtc.dart';

import '../../../audio/sound_output_router.dart';
import '../../settings/providers/notification_sound_controller.dart';
import '../providers/mic_preview.dart';
import '../providers/phone_quality.dart';
import 'audio_route_picker.dart';
import 'microphone_choices.dart';
import '../providers/speaker_route_provider.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_settings_controller.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_hairline.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../../settings/widgets/settings_toggle_row.dart';

const speakerTestButtonKey = ValueKey('speaker-test-button');
const windowsMicHelpKey = ValueKey('windows-mic-enhancements-help');

/// Which rows an [AudioDeviceSection] shows, so Voice settings can give the
/// microphone and the speaker a card each.
enum AudioDevicePart { all, microphone, microphoneOptions, speaker }

class AudioDeviceSection extends ConsumerStatefulWidget {
  const AudioDeviceSection({
    super.key,
    this.embedded = false,
    this.part = AudioDevicePart.all,
    this.windows,
    this.ios,
    this.routePicker,
  });

  /// Whether to show the iOS route picker; null reads the host, tests pass it.
  final bool? ios;

  /// Stands in for the native route button in tests.
  final Widget? routePicker;

  /// Whether to show the Windows-only help; null reads the host, tests pass it.
  final bool? windows;

  /// Rows only, for a card another section already owns.
  final bool embedded;
  final AudioDevicePart part;

  @override
  ConsumerState<AudioDeviceSection> createState() => _AudioDeviceSectionState();
}

class _AudioDeviceSectionState extends ConsumerState<AudioDeviceSection> {
  List<AudioDevice> _inputs = const [];
  List<AudioDevice> _outputs = const [];
  // The empty lists before the first answer must not read as "unplugged".
  bool _listed = false;
  StreamSubscription<void>? _changes;

  @override
  void initState() {
    super.initState();
    unawaited(_refresh());
    _changes = ref
        .read(voiceControllerProvider.notifier)
        .devices
        .audioDeviceChanges
        .listen((_) => unawaited(_refresh()));
  }

  Future<void> _refresh() async {
    final notifier = ref.read(voiceControllerProvider.notifier);
    final inputs = await notifier.devices.audioInputDevices();
    final outputs = await notifier.devices.audioOutputDevices();
    if (!mounted) return;
    setState(() {
      _inputs = inputs;
      _outputs = outputs;
      _listed = true;
    });
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Opening the capture is what makes some hosts list their devices at all.
    ref.listen(micPreviewProvider.select((r) => r.status), (before, now) {
      if (now == MicPreviewStatus.live && before != now) unawaited(_refresh());
    });
    final settings = ref.watch(voiceSettingsControllerProvider);
    final notifier = ref.read(voiceControllerProvider.notifier);
    final settingsNotifier = ref.read(voiceSettingsControllerProvider.notifier);
    // Capability, not width: a phone with an output picker keeps the picker.
    final showSpeakerToggle =
        !notifier.devices.supportsAudioOutputSelection &&
        ref.watch(speakerRouteProvider).supported;

    final onIOS = widget.ios ?? isIOSHost;
    final part = widget.part;
    final all = part == AudioDevicePart.all;
    final mic = all || part == AudioDevicePart.microphone;
    final micOptions = all || part == AudioDevicePart.microphoneOptions;
    final speaker = all || part == AudioDevicePart.speaker;
    final rows = [
      if (mic && onIOS)
        AudioRoutePickerRow(picker: widget.routePicker)
      else if (mic)
        _DevicePickerRow(
          label: all ? 'Microphone' : 'Input device',
          kind: 'mic',
          icon: AppIcons.mic,
          supported: notifier.devices.supportsAudioInputSelection,
          unsupportedCaption: 'This platform routes microphones automatically.',
          devices: _inputs,
          listed: _listed,
          selectedId: settings.audioInputDeviceId,
          onChanged: settingsNotifier.setAudioInputDevice,
          phoneQuality:
              ref.watch(phoneQualityInputsProvider).valueOrNull ?? const {},
        ),
      // By platform, not width: it describes an OS setting, not a layout.
      if (micOptions && (widget.windows ?? isWindowsHost))
        const _WindowsEnhancementsNote(key: windowsMicHelpKey),
      if (micOptions && notifier.devices.supportsAudioInputSelection)
        SettingsToggleRow(
          label: 'Switch if mic stops working',
          description: 'Use another microphone when yours goes silent.',
          value: settings.micFallbackEnabled,
          semanticLabel: 'Switch microphone if mine stops working',
          onChanged: settingsNotifier.setMicFallbackEnabled,
        ),
      if (speaker && showSpeakerToggle)
        SettingsToggleRow(
          label: 'Use loudspeaker',
          description: 'Off plays calls through the earpiece.',
          value: settings.speakerPreferred,
          semanticLabel: 'Play calls through the loudspeaker',
          onChanged: settingsNotifier.setSpeakerPreferred,
        )
      else if (speaker && !onIOS)
        _DevicePickerRow(
          label: all ? 'Speaker' : 'Output device',
          kind: 'speaker',
          icon: AppIcons.speaker,
          supported: notifier.devices.supportsAudioOutputSelection,
          unsupportedCaption:
              'This platform always plays a call through its default output.',
          devices: _outputs,
          listed: _listed,
          selectedId: settings.audioOutputDeviceId,
          onChanged: settingsNotifier.setAudioOutputDevice,
          // A test that cannot follow the chosen speaker would only test some other one.
          trailingAction: ref.read(soundOutputRouterProvider).testable
              ? const SpeakerTestButton()
              : null,
        ),
    ];
    if (widget.embedded) return SettingsRowGroup(children: rows);
    return SettingsSectionCard(
      title: 'Input and output devices',
      children: rows,
    );
  }
}

class SpeakerTestButton extends ConsumerWidget {
  const SpeakerTestButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Rebuilt when the pick changes: whether the chime follows it depends on it.
    ref.watch(
      voiceSettingsControllerProvider.select((s) => s.audioOutputDeviceId),
    );
    return AppIconButton(
      key: speakerTestButtonKey,
      icon: AppIcons.play,
      semanticLabel: 'Test speaker',
      tooltip: 'Test speaker',
      size: AppIconButtonSize.sm,
      onPressed: () => unawaited(
        ref.read(notificationSoundControllerProvider).playSpeakerTest(),
      ),
    );
  }
}

/// A note rather than a link: the app only opens http and https links, and
/// the Sound settings page is an `ms-settings:` one.
class _WindowsEnhancementsNote extends StatelessWidget {
  const _WindowsEnhancementsNote({super.key});

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SettingsCardBlock(
      gap: AppSpacing.s4,
      children: [
        Text(
          'Windows enhancements',
          style: AppText.ui.copyWith(color: tokens.textPrimary),
        ),
        Text(
          'Windows can process your voice a second time. If you sound '
          "muffled, turn off audio enhancements in your microphone's "
          'properties in Sound settings.',
          style: AppText.caption.copyWith(color: tokens.textSecondary),
        ),
      ],
    );
  }
}

class _DevicePickerRow extends StatelessWidget {
  const _DevicePickerRow({
    required this.label,
    required this.kind,
    required this.icon,
    required this.supported,
    required this.unsupportedCaption,
    required this.devices,
    required this.listed,
    required this.selectedId,
    required this.onChanged,
    this.trailingAction,
    this.phoneQuality = const {},
  });

  final String label;
  final Widget? trailingAction;

  /// How the unplugged warning names the device: mic or speaker.
  final String kind;
  final IconData icon;
  final bool supported;
  final String unsupportedCaption;
  final List<AudioDevice> devices;
  final bool listed;
  final String? selectedId;
  final ValueChanged<AudioDevice?> onChanged;

  /// Ids marked as sounding like a phone call.
  final Set<String> phoneQuality;

  @override
  Widget build(BuildContext context) {
    if (!supported) {
      return SettingsDetailRow(
        title: label,
        detail: unsupportedCaption,
        trailing: Text(
          'Default',
          style: AppText.caption.copyWith(
            color: Theme.of(context).extension<AppTokens>()!.textSecondary,
          ),
        ),
      );
    }

    final tokens = Theme.of(context).extension<AppTokens>()!;
    final resolved = resolveAudioDevice(devices, selectedId);
    final unplugged = listed && selectedId != null && resolved == null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsSelectRow<String>(
          label: label,
          trailingAction: trailingAction,
          sheetTitle: label,
          value: resolved?.id ?? systemDefaultDeviceId,
          choices: audioDeviceChoices(devices, phoneQuality: phoneQuality),
          onChanged: (id) {
            if (id == systemDefaultDeviceId) return onChanged(null);
            // The list can change between opening the sheet and picking.
            final device = devices.where((d) => d.id == id).firstOrNull;
            if (device != null) onChanged(device);
          },
        ),
        if (resolved != null && phoneQuality.contains(resolved.id))
          const _PhoneQualityLine(),
        if (unplugged)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s16,
              0,
              AppSpacing.s16,
              AppSpacing.s12,
            ),
            child: Row(
              spacing: AppSpacing.s8,
              children: [
                Icon(
                  AppIcons.warning,
                  size: AppSizes.icon16,
                  color: tokens.warnText,
                ),
                Expanded(
                  child: Text(
                    "Your chosen $kind isn't connected. Using the system "
                    'default.',
                    style: AppText.caption.copyWith(color: tokens.warnText),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _PhoneQualityLine extends StatelessWidget {
  const _PhoneQualityLine();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.s16,
      0,
      AppSpacing.s16,
      AppSpacing.s12,
    ),
    child: Text(
      phoneQualityMark,
      style: AppText.caption.copyWith(
        color: Theme.of(context).extension<AppTokens>()!.textSecondary,
      ),
    ),
  );
}
