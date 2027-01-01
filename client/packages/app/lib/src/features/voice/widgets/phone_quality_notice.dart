// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells the person their microphone sounds like a phone call, and offers the picker.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/status_pill.dart';
import '../../settings/widgets/settings_select_row.dart';
import '../providers/phone_quality.dart';
import '../providers/voice_controller.dart';
import '../providers/voice_settings_controller.dart';
import 'call_notice.dart';
import 'microphone_choices.dart';

CallNotice? phoneQualityNotice(WidgetRef ref) {
  final mic = ref.watch(phoneMicNoticeProvider);
  if (mic == null) return null;
  final what = mic.headset ? 'headset' : 'microphone';
  return (
    id: 'phone-quality:${mic.deviceId}',
    child: Builder(
      builder: (context) => StatusPill(
        icon: AppIcons.mic,
        message: 'Your $what is in phone quality.',
        onDismiss: ref.read(phoneMicNoticeProvider.notifier).dismiss,
        action: StatusAction(
          label: 'Change microphone',
          icon: AppIcons.mic,
          onPressed: () => unawaited(_changeMicrophone(context)),
        ),
      ),
    ),
  );
}

Future<void> _changeMicrophone(BuildContext context) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final controller = container.read(voiceControllerProvider.notifier);
  final devices = await controller.devices.audioInputDevices();
  final marked = await controller.health.phoneQualityInputs();
  if (!context.mounted) return;
  final picked = await SettingsSelectRow.pick<String>(
    context,
    title: 'Microphone',
    value:
        container.read(voiceSettingsControllerProvider).audioInputDeviceId ??
        systemDefaultDeviceId,
    choices: audioDeviceChoices(devices, phoneQuality: marked),
  );
  if (picked == null) return;
  await container
      .read(voiceSettingsControllerProvider.notifier)
      .setAudioInputDevice(devices.where((d) => d.id == picked).firstOrNull);
}
