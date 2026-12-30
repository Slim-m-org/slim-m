// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What this deployment asks of a second factor: the operator's own choice,
/// beside [JoinPolicyRow] since both are `/space/settings` and both are one row
/// with no screen of their own.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';
import 'optimistic_setting_row.dart';
import 'settings_select_row.dart';

const _rowLabel = 'Two-factor authentication';

/// `off` is worded as "nobody new" rather than "off", because it does not turn
/// an existing factor off and a label saying otherwise would be a lie an
/// operator acts on.
const _choices = [
  SettingsChoice(value: api.TotpPolicy.off, label: 'Nobody new can turn it on'),
  SettingsChoice(value: api.TotpPolicy.optional, label: 'Optional'),
  SettingsChoice(
    value: api.TotpPolicy.requiredForElevated,
    label: 'Required of admins',
  ),
];

class TotpPolicyRow extends StatelessWidget {
  const TotpPolicyRow({super.key});

  /// Only the second-factor field is sent, so this row cannot change the join
  /// policy even when its snapshot of it is stale.
  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<api.SpaceSettings, api.TotpPolicy>(
        source: spaceSettingsProvider,
        read: (settings) => settings.totpPolicy,
        write: (container, _, policy) => container
            .read(settingsActionsProvider)
            .setSpaceSettings(api.SpaceSettingsUpdate(totpPolicy: policy)),
        whatFailed: 'change the two-factor policy',
        loading: const AppListRow(label: _rowLabel, meta: 'Loading…'),
        loadError: 'Could not load the two-factor policy.',
        row: (value, onChanged) => SettingsSelectRow<api.TotpPolicy>(
          label: _rowLabel,
          description: 'A code on top of the password.',
          value: value,
          choices: _choices,
          enabled: onChanged != null,
          onChanged: (chosen) => onChanged?.call(chosen),
        ),
      );
}
