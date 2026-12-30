// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Closing the door for a while, without touching how people join otherwise.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;

import '../providers/join_gate_providers.dart';
import '../providers/settings_actions.dart';
import 'optimistic_setting_row.dart';
import 'settings_toggle_row.dart';

const _label = 'Pause new members';

class JoinPauseRow extends StatelessWidget {
  const JoinPauseRow({super.key});

  /// A failed load is said by the rules card, which reads the same answer.
  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<api.JoinGate, bool>(
        source: joinGateProvider,
        read: (gate) => gate.joinsPaused,
        write: (container, gate, isPaused) => container
            .read(settingsActionsProvider)
            .setJoinGate(
              api.JoinGate(
                enabled: gate.enabled,
                rules: gate.rules,
                rulesChannelId: gate.rulesChannelId,
                joinsPaused: isPaused,
              ),
            ),
        whatFailed: 'pause new members',
        row: (value, onChanged) => SettingsToggleRow(
          label: _label,
          description: 'Nobody new can join, even with an invite.',
          semanticLabel: _label,
          value: value,
          onChanged: onChanged,
        ),
      );
}
