// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space's video limits: which codec senders prefer and the most a video track may use.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/load_error_block.dart';
import '../../../../widgets/optimistic_setting_state.dart';
import '../../../../widgets/run_guarded.dart';
import '../../../voice/widgets/video_quality_labels.dart'
    show videoBitrateLabel;
import '../../widgets/settings_save_feedback.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';

const _codecChoices = <(String, String)>[
  ('Auto', 'auto'),
  ('Software', 'software'),
  ('H.264', 'h264'),
];

/// Kilobits per second; all inside the server's settable range, with 0 for automatic.
const _bitratePresets = <int>[0, 1000, 2500, 5000, 10000];

class VideoLimitsSection extends ConsumerStatefulWidget {
  const VideoLimitsSection({super.key});

  @override
  ConsumerState<VideoLimitsSection> createState() => _VideoLimitsSectionState();
}

class _VideoLimitsSectionState extends ConsumerState<VideoLimitsSection>
    with
        GuardedActionState<VideoLimitsSection>,
        OptimisticSettingState<VideoLimitsSection, api.SpaceVideoLimits> {
  Future<void> _save(api.SpaceVideoLimits next) => saveOptimistic(
    next,
    whatFailed: 'change the video limits',
    action: () => ref.read(apiProvider).setSpaceVideoLimits(next),
    refresh: spaceVideoLimitsProvider,
  );

  @override
  Widget build(BuildContext context) {
    final served = ref.watch(spaceVideoLimitsProvider);
    ref.listen(spaceVideoLimitsProvider, (_, next) => retireOptimistic(next));
    final current = optimistic ?? served.valueOrNull;
    final bitrates = {
      ..._bitratePresets,
      if (current != null) current.maxBitrateKbps,
    }.toList()..sort();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: 'Video limits',
          description: 'Applied by every sender, camera and screen share.',
          children: [
            if (current != null) ...[
              SettingsSegmentedRow<String>(
                label: 'Codec',
                value: current.codec,
                choices: [
                  for (final (label, wire) in _codecChoices)
                    SettingsChoice(value: wire, label: label),
                ],
                onChanged: saving
                    ? (_) {}
                    : (wire) => _save(current.copyWith(codec: wire)),
              ),
              SettingsSegmentedRow<int>(
                label: 'Maximum bitrate',
                value: current.maxBitrateKbps,
                choices: [
                  for (final kbps in bitrates)
                    SettingsChoice(value: kbps, label: videoBitrateLabel(kbps)),
                ],
                onChanged: saving
                    ? (_) {}
                    : (kbps) => _save(current.copyWith(maxBitrateKbps: kbps)),
              ),
            ],
            if (served.hasError && current == null)
              LoadErrorBlock(
                message: 'Could not load the video limits.',
                onRetry: () => ref.invalidate(spaceVideoLimitsProvider),
              ),
          ],
        ),
        SettingsSaveFeedback(
          tick: successTick,
          error: actionError,
          onDismissError: clearActionError,
        ),
      ],
    );
  }
}
