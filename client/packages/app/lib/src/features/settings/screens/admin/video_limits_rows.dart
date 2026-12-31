// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space's video limits: which codec senders prefer and the most a video
/// track may use, for camera and screen share alike.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../voice/widgets/video_quality_labels.dart'
    show videoBitrateLabel;
import '../../widgets/optimistic_setting_row.dart';
import '../../widgets/settings_hairline.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';

const _codecChoices = <SettingsChoice<String>>[
  SettingsChoice(value: 'auto', label: 'Auto'),
  SettingsChoice(value: 'software', label: 'Software'),
  SettingsChoice(value: 'h264', label: 'H.264'),
];

/// Kilobits per second; all inside the server's settable range, with 0 for automatic.
const _bitratePresets = <int>[0, 1000, 2500, 5000, 10000];

/// What is limited, in a word or two, for the fold these rows sit in.
String videoLimitsSummary(api.SpaceVideoLimits? limits) {
  if (limits == null) return '';
  final set = [
    if (limits.codec != 'auto')
      _codecChoices.where((c) => c.value == limits.codec).firstOrNull?.label,
    if (limits.maxBitrateKbps > 0) videoBitrateLabel(limits.maxBitrateKbps),
  ].nonNulls;
  return set.isEmpty ? 'Automatic' : set.join(', ');
}

class VideoLimitsRows extends StatelessWidget {
  const VideoLimitsRows({super.key});

  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<api.SpaceVideoLimits, api.SpaceVideoLimits>(
        source: spaceVideoLimitsProvider,
        read: (served) => served,
        write: (container, _, next) async {
          await container.read(apiProvider).setSpaceVideoLimits(next);
        },
        whatFailed: 'change the video limits',
        loadError: 'Could not load the video limits.',
        row: (limits, onChanged) => SettingsRowGroup(
          children: [
            SettingsSegmentedRow<String>(
              label: 'Codec',
              value: limits.codec,
              choices: _codecChoices,
              onChanged: (wire) =>
                  onChanged?.call(limits.copyWith(codec: wire)),
            ),
            SettingsSelectRow<int>(
              label: 'Maximum bitrate',
              value: limits.maxBitrateKbps,
              choices: [
                for (final kbps in {
                  ..._bitratePresets,
                  limits.maxBitrateKbps,
                }.toList()..sort())
                  SettingsChoice(value: kbps, label: videoBitrateLabel(kbps)),
              ],
              enabled: onChanged != null,
              onChanged: (kbps) =>
                  onChanged?.call(limits.copyWith(maxBitrateKbps: kbps)),
            ),
          ],
        ),
      );
}
