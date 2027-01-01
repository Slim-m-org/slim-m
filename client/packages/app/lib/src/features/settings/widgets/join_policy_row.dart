// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who can join this Space at all, before anything else is asked of them.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/join_checks_provider.dart';
import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';
import 'optimistic_setting_row.dart';
import 'settings_select_row.dart';

const _rowLabel = 'Who can join';

const _choices = [
  SettingsChoice(value: api.JoinPolicy.invite, label: 'People with an invite'),
  SettingsChoice(value: api.JoinPolicy.open, label: 'Anyone with the address'),
];

class JoinPolicyRow extends StatelessWidget {
  const JoinPolicyRow({super.key});

  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<api.SpaceSettings, api.JoinPolicy>(
        source: spaceSettingsProvider,
        read: (settings) => settings.joinPolicy,
        write: (container, _, policy) async {
          await container
              .read(settingsActionsProvider)
              .setSpaceSettings(api.SpaceSettingsUpdate(joinPolicy: policy));
          // The check for banned people can follow who may join.
          container.invalidate(joinChecksProvider);
        },
        whatFailed: 'change who can join',
        loading: const AppListRow(label: _rowLabel, meta: 'Loading…'),
        loadError: 'Could not load who can join.',
        row: (value, onChanged) => SettingsSelectRow<api.JoinPolicy>(
          label: _rowLabel,
          value: value,
          choices: _choices,
          enabled: onChanged != null,
          onChanged: (chosen) => onChanged?.call(chosen),
        ),
      );
}
