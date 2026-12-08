// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space's AFK timeout: how long a member may stay silent in a call, and what happens then.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../widgets/load_error_block.dart';
import '../../../../widgets/optimistic_setting_state.dart';
import '../../../../widgets/run_guarded.dart';
import '../../../channels/providers/channel_permissions.dart';
import '../../widgets/settings_save_feedback.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';

/// Minutes, all inside the server's settable range, with 0 for off.
const _timeoutPresets = <int>[0, 1, 5, 10, 15, 30, 60];

const _noChannel = '';

String _timeoutLabel(int minutes) => switch (minutes) {
  0 => 'Never',
  60 => '1 hour',
  1 => '1 minute',
  _ when minutes % 60 == 0 => '${minutes ~/ 60} hours',
  _ => '$minutes minutes',
};

class AfkSection extends ConsumerStatefulWidget {
  const AfkSection({super.key});

  @override
  ConsumerState<AfkSection> createState() => _AfkSectionState();
}

class _AfkSectionState extends ConsumerState<AfkSection>
    with
        GuardedActionState<AfkSection>,
        OptimisticSettingState<AfkSection, api.SpaceAfk> {
  Future<void> _save(api.SpaceAfk next) => saveOptimistic(
    next,
    whatFailed: 'change the AFK timeout',
    action: () => ref.read(apiProvider).setSpaceAfk(next),
    refresh: spaceAfkProvider,
  );

  @override
  Widget build(BuildContext context) {
    final served = ref.watch(spaceAfkProvider);
    ref.listen(spaceAfkProvider, (_, next) => retireOptimistic(next));
    final current = optimistic ?? served.valueOrNull;
    final channels =
        ref.watch(myVisibleChannelsProvider).valueOrNull ?? const [];
    final timeouts = {
      ..._timeoutPresets,
      if (current != null) current.timeoutMinutes,
    }.toList()..sort();
    final voiceChannels = [
      const SettingsChoice(value: _noChannel, label: 'None'),
      for (final c in channels.where((c) => c.kind == 'voice'))
        SettingsChoice(value: c.id, label: c.name),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          title: 'AFK timeout',
          description: 'Acts on members who stay silent in a call.',
          children: [
            if (current != null) ...[
              SettingsSelectRow<int>(
                label: 'Silent for',
                value: current.timeoutMinutes,
                choices: [
                  for (final minutes in timeouts)
                    SettingsChoice(
                      value: minutes,
                      label: _timeoutLabel(minutes),
                    ),
                ],
                onChanged: saving
                    ? (_) {}
                    : (minutes) =>
                          _save(current.copyWith(timeoutMinutes: minutes)),
              ),
              if (current.timeoutMinutes > 0) ...[
                SettingsSegmentedRow<String>(
                  label: 'Then',
                  value: current.action,
                  choices: const [
                    SettingsChoice(value: 'disconnect', label: 'Disconnect'),
                    SettingsChoice(value: 'move', label: 'Move'),
                  ],
                  onChanged: saving
                      ? (_) {}
                      : (action) => _save(current.copyWith(action: action)),
                ),
                if (current.action == 'move')
                  SettingsSelectRow<String>(
                    label: 'AFK channel',
                    description:
                        'Members are muted there. With none, they are disconnected.',
                    value:
                        voiceChannels.any(
                          (c) => c.value == (current.channelId ?? _noChannel),
                        )
                        ? current.channelId ?? _noChannel
                        : _noChannel,
                    choices: voiceChannels,
                    onChanged: saving
                        ? (_) {}
                        : (id) => _save(
                            id == _noChannel
                                ? current.copyWith(clearChannel: true)
                                : current.copyWith(channelId: id),
                          ),
                  ),
              ],
            ],
            if (served.hasError && current == null)
              LoadErrorBlock(
                message: 'Could not load the AFK timeout.',
                onRetry: () => ref.invalidate(spaceAfkProvider),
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
