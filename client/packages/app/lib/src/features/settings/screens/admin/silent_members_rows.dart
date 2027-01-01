// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What happens to members who stay silent in a call: after how long, and
/// whether they are disconnected or moved.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../channels/providers/channel_permissions.dart';
import '../../widgets/optimistic_setting_row.dart';
import '../../widgets/settings_hairline.dart';
import '../../widgets/settings_section_header.dart';
import '../../widgets/settings_select_row.dart';

/// Minutes, all inside the server's settable range, with 0 for off.
const _timeoutPresets = <int>[0, 1, 5, 10, 15, 30, 60];

const _noChannel = '';

String _timeoutLabel(int minutes) => switch (minutes) {
  0 => 'Do nothing',
  60 => 'After 1 hour',
  1 => 'After 1 minute',
  _ when minutes % 60 == 0 => 'After ${minutes ~/ 60} hours',
  _ => 'After $minutes minutes',
};

class SilentMembersRows extends ConsumerWidget {
  const SilentMembersRows({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final channels =
        ref.watch(myVisibleChannelsProvider).valueOrNull ?? const [];
    final voiceChannels = [
      const SettingsChoice(value: _noChannel, label: 'None'),
      for (final c in channels.where((c) => c.kind == 'voice'))
        SettingsChoice(value: c.id, label: c.name),
    ];
    return OptimisticSettingRow<api.SpaceAfk, api.SpaceAfk>(
      source: spaceAfkProvider,
      read: (served) => served,
      write: (container, _, next) async {
        await container.read(apiProvider).setSpaceAfk(next);
      },
      whatFailed: 'change what happens to silent members',
      loadError: 'Could not load what happens to silent members.',
      loading: const _TimeoutRow(minutes: null, onChanged: null),
      row: (afk, onChanged) => SettingsRowGroup(
        children: [
          _TimeoutRow(
            minutes: afk.timeoutMinutes,
            onChanged: onChanged == null
                ? null
                : (minutes) => onChanged(afk.copyWith(timeoutMinutes: minutes)),
          ),
          if (afk.timeoutMinutes > 0) ..._then(afk, onChanged, voiceChannels),
        ],
      ),
    );
  }

  List<Widget> _then(
    api.SpaceAfk afk,
    ValueChanged<api.SpaceAfk>? onChanged,
    List<SettingsChoice<String>> voiceChannels,
  ) {
    final isKnown = voiceChannels.any((c) => c.value == afk.channelId);
    return [
      SettingsSelectRow<String>(
        label: 'Then',
        sub: true,
        value: afk.action,
        choices: const [
          SettingsChoice(value: 'disconnect', label: 'Disconnect'),
          SettingsChoice(value: 'move', label: 'Move'),
        ],
        enabled: onChanged != null,
        onChanged: (action) => onChanged?.call(afk.copyWith(action: action)),
      ),
      if (afk.action == 'move') ...[
        SettingsSelectRow<String>(
          label: 'Move to',
          sub: true,
          value: isKnown ? afk.channelId : _noChannel,
          choices: voiceChannels,
          enabled: onChanged != null,
          onChanged: (id) => onChanged?.call(
            id == _noChannel
                ? afk.copyWith(clearChannel: true)
                : afk.copyWith(channelId: id),
          ),
        ),
        SettingsSubRow(
          label: isKnown
              ? 'They are muted there.'
              : 'Without a channel they are disconnected.',
        ),
      ],
    ];
  }
}

class _TimeoutRow extends StatelessWidget {
  const _TimeoutRow({required this.minutes, required this.onChanged});

  /// Null until the server has answered.
  final int? minutes;
  final ValueChanged<int>? onChanged;

  @override
  Widget build(BuildContext context) {
    final timeouts = {..._timeoutPresets, ?minutes}.toList()..sort();
    return SettingsSelectRow<int>(
      label: 'Silent members',
      value: minutes,
      unknownLabel: '',
      choices: [
        for (final minutes in timeouts)
          SettingsChoice(value: minutes, label: _timeoutLabel(minutes)),
      ],
      enabled: onChanged != null,
      onChanged: (minutes) => onChanged?.call(minutes),
    );
  }
}
