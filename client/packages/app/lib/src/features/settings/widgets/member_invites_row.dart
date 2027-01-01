// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether any member may invite, beside who may join.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' as api;

import '../../../providers/server_info.dart';
import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';
import 'optimistic_setting_row.dart';
import 'settings_toggle_row.dart';

class MemberInvitesRow extends StatelessWidget {
  const MemberInvitesRow({super.key});

  /// A failed load is said by the row about who can join, which reads the same answer.
  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<api.SpaceSettings, bool>(
        source: spaceSettingsProvider,
        read: (settings) => settings.membersCanInvite,
        write: (container, _, on) async {
          await container
              .read(settingsActionsProvider)
              .setSpaceSettings(api.SpaceSettingsUpdate(membersCanInvite: on));
          container.invalidate(serverInfoProvider);
        },
        whatFailed: 'change who can invite',
        row: (value, onChanged) => SettingsToggleRow(
          label: 'Members can invite',
          description: 'Any member can make a one-use link for a day.',
          semanticLabel: 'Members can invite',
          value: value,
          onChanged: onChanged,
        ),
      );
}
