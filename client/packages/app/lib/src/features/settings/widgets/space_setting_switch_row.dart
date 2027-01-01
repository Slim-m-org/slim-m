// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// One Space-wide on/off setting as a row of a card, saved on its own through
/// PATCH /space/settings.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart';

import '../../../providers/server_info.dart';
import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';
import 'optimistic_setting_row.dart';
import 'settings_toggle_row.dart';

class SpaceSettingSwitchRow extends StatelessWidget {
  const SpaceSettingSwitchRow({
    super.key,
    required this.label,
    required this.whatFailed,
    required this.read,
    required this.update,
    this.description,
    this.isAvailable = true,
    this.loadError,
  });

  final String label;
  final String? description;

  /// Finishes "Could not ..." when the save is refused.
  final String whatFailed;
  final bool Function(SpaceSettings settings) read;
  final SpaceSettingsUpdate Function(bool value) update;

  /// False where the server cannot do it: the switch still turns off, never on.
  final bool isAvailable;

  /// See [OptimisticSettingRow.loadError].
  final String? loadError;

  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<SpaceSettings, bool>(
        source: spaceSettingsProvider,
        read: read,
        write: (container, _, value) async {
          await container
              .read(settingsActionsProvider)
              .setSpaceSettings(update(value));
          container.invalidate(serverInfoProvider);
        },
        whatFailed: whatFailed,
        loadError: loadError,
        loading: _toggle(value: false, onChanged: null),
        row: (value, onChanged) => _toggle(
          value: value,
          onChanged: onChanged == null || (!isAvailable && !value)
              ? null
              : (next) => isAvailable || !next ? onChanged(next) : null,
        ),
      );

  Widget _toggle({
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) => SettingsToggleRow(
    label: label,
    description: description,
    semanticLabel: label,
    value: value,
    onChanged: onChanged,
  );
}
