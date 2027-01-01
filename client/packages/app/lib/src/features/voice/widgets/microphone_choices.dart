// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The rows of a device picker, shared by Voice settings and the call notice.
library;

import 'package:slimm_rtc/rtc.dart' show AudioDevice;

import '../../settings/widgets/settings_select_row.dart';

/// Stands for the system default, since [SettingsSelectRow] reserves null for "not known".
const systemDefaultDeviceId = '';

/// The quiet mark on a microphone that sounds like a phone call.
const phoneQualityMark = 'Phone quality';

List<SettingsChoice<String>> audioDeviceChoices(
  List<AudioDevice> devices, {
  Set<String> phoneQuality = const {},
}) => [
  const SettingsChoice(value: systemDefaultDeviceId, label: 'System default'),
  for (final device in devices)
    SettingsChoice(
      value: device.id,
      label: device.label.isEmpty ? 'Unnamed device' : device.label,
      detail: phoneQuality.contains(device.id) ? phoneQualityMark : null,
    ),
];
