// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Space's default for strong noise removal, on the Calls page and in the
/// first-run setup.
library;

import 'package:flutter/widgets.dart';
import 'package:slimm_api/api.dart';

import '../../widgets/space_setting_switch_row.dart';

class StrongNoiseRow extends StatelessWidget {
  const StrongNoiseRow({super.key, this.loadError});

  /// Set where no neighbour says that the settings did not load.
  final String? loadError;

  @override
  Widget build(BuildContext context) => SpaceSettingSwitchRow(
    label: 'Strong noise removal',
    description: 'For members who have not chosen their own.',
    whatFailed: 'change strong noise removal',
    read: (settings) => settings.strongNoiseSuppression,
    update: (enabled) => SpaceSettingsUpdate(strongNoiseSuppression: enabled),
    loadError: loadError,
  );
}
