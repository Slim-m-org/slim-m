// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The tallest resolution a screen share may use, on the Calls page and in the
/// first-run setup.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' show SlimmApiSpace;

import '../../../../preset_options.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../widgets/optimistic_setting_row.dart';
import '../../widgets/settings_segmented_row.dart';
import '../../widgets/settings_select_row.dart';

/// All inside the server's settable range (360 to 2160); 2160 is the default a
/// deployment keeps until an admin sets one.
const _presets = <(String, int)>[
  ('720p', 720),
  ('1080p', 1080),
  ('1440p', 1440),
  ('2160p', 2160),
];

/// Client-advertised, so this is the only enforcement there is: a client reads
/// it and caps its own capture before a share starts.
class ScreenShareQualityRow extends StatelessWidget {
  const ScreenShareQualityRow({super.key});

  @override
  Widget build(BuildContext context) => OptimisticSettingRow<int, int>(
    source: spaceScreenShareCeilingProvider,
    read: (served) => served,
    write: (container, _, height) async {
      await container.read(apiProvider).setSpaceScreenShareMaxHeight(height);
    },
    whatFailed: 'change the screen share quality',
    loadError: 'Could not load the screen share quality.',
    loading: _row(null, null),
    row: _row,
  );

  Widget _row(int? height, ValueChanged<int>? onChanged) =>
      SettingsSegmentedRow<int?>(
        label: 'Screen share quality',
        value: height,
        choices: [
          for (final (label, value)
              in height == null
                  ? _presets
                  : presetsIncluding(_presets, height, (h) => '${h}p'))
            SettingsChoice(value: value, label: label),
        ],
        onChanged: (next) => onChanged?.call(next!),
      );
}
