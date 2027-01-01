// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The most objects one channel canvas can hold, on the Messages and files page.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart' show SlimmApiSpace;

import '../../../../format.dart';
import '../../../../preset_options.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../canvas/widgets/canvas_memory_estimate.dart';
import '../../widgets/optimistic_setting_row.dart';
import '../../widgets/settings_select_row.dart';

/// All inside the server's settable range (100 to 100000); 20000 is the
/// default a deployment keeps until an admin sets one.
const _presets = <(String, int)>[
  ('5,000', 5000),
  ('10,000', 10000),
  ('20,000', 20000),
  ('50,000', 50000),
];

/// What [cap] costs whoever opens a full canvas; where the number comes from
/// and how far to trust it is in `canvas_memory_estimate.dart`.
String canvasCapConsequence(int cap) {
  final about = canvasMemoryEstimateIsExtrapolated(cap)
      ? 'Very roughly'
      : 'About';
  final megabytes = estimateCanvasMemoryMb(cap).round();
  return '$about $megabytes MB of memory for each full canvas.';
}

class CanvasCapRow extends StatelessWidget {
  const CanvasCapRow({super.key});

  static const label = 'Objects on one canvas';

  @override
  Widget build(BuildContext context) => OptimisticSettingRow<int, int>(
    source: spaceCanvasCapProvider,
    read: (served) => served,
    write: (container, _, cap) async {
      await container.read(apiProvider).setSpaceCanvasObjectCap(cap);
    },
    whatFailed: 'change the canvas object cap',
    loadError: 'Could not load the canvas object cap.',
    row: (cap, onChanged) => SettingsSelectRow<int>(
      label: label,
      description: canvasCapConsequence(cap),
      value: cap,
      choices: [
        for (final (label, value) in presetsIncluding(
          _presets,
          cap,
          formatCount,
        ))
          SettingsChoice(value: value, label: label),
      ],
      enabled: onChanged != null,
      onChanged: (next) => onChanged?.call(next),
    ),
  );
}
