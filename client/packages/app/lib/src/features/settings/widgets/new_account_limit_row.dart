// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How long a new account is held back: one choice in the Joining card.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;

import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';
import 'optimistic_setting_row.dart';
import 'settings_select_row.dart';

const newAccountLimitsLabel = 'New account limits';
const newAccountLimitsDescription =
    'Hold back links, files and new private messages from new accounts.';

/// The choice that follows who may join, which no length of time stands for.
const _automatic = -1;

const _choices = [
  SettingsChoice(value: _automatic, label: 'Automatic'),
  SettingsChoice(value: 0, label: 'Off'),
  SettingsChoice(value: 3600, label: '1 hour'),
  SettingsChoice(value: 86400, label: '1 day'),
  SettingsChoice(value: 259200, label: '3 days'),
  SettingsChoice(value: 604800, label: '7 days'),
];

class NewAccountLimitRow extends StatelessWidget {
  const NewAccountLimitRow({super.key});

  /// A server without the limits sends nothing, and gets no row; a failed load is the card's to say.
  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<api.SpaceSettings, int>(
        source: spaceSettingsProvider,
        read: (settings) {
          final seconds = settings.newAccountLimitSeconds;
          if (seconds == null) return null;
          return settings.newAccountLimitAutomatic ? _automatic : seconds;
        },
        write: (container, _, seconds) => container
            .read(settingsActionsProvider)
            .setSpaceSettings(
              api.SpaceSettingsUpdate(
                newAccountLimitSeconds: seconds == _automatic ? null : seconds,
                newAccountLimitAutomatic: seconds == _automatic,
              ),
            ),
        whatFailed: 'change the new account limits',
        row: (value, onChanged) => SettingsSelectRow<int>(
          label: newAccountLimitsLabel,
          description: newAccountLimitsDescription,
          value: value,
          choices: _choices,
          enabled: onChanged != null,
          onChanged: (chosen) => onChanged?.call(chosen),
        ),
      );
}
