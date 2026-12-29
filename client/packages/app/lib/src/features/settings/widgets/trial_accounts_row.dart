// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether invites that allow it may create passwordless trial accounts: one
/// switch in the Joining card, beside [JoinPolicyRow].
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';
import 'optimistic_setting_row.dart';
import 'settings_toggle_row.dart';

const trialAccountsLabel = 'Trial accounts';

class TrialAccountsRow extends StatelessWidget {
  const TrialAccountsRow({super.key});

  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<api.SpaceSettings, bool>(
        source: spaceSettingsProvider,
        read: (settings) => settings.trialAccounts,
        write: (container, _, on) => container
            .read(settingsActionsProvider)
            .setSpaceSettings(api.SpaceSettingsUpdate(trialAccounts: on)),
        whatFailed: 'change trial accounts',
        loading: const AppListRow(
          label: trialAccountsLabel,
          leading: Icon(AppIcons.members),
          meta: 'Loading…',
        ),
        loadError: 'Could not load trial accounts.',
        row: (value, onChanged) => SettingsToggleRow(
          label: trialAccountsLabel,
          description: 'Let invites that allow it start with a username only.',
          semanticLabel: trialAccountsLabel,
          value: value,
          onChanged: onChanged,
        ),
      );
}
