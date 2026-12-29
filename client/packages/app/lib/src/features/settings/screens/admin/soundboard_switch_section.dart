// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether calls in this Space have a soundboard at all. The clips below it stay either way.
library;

import 'package:flutter/material.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../widgets/settings_section_header.dart';
import '../../widgets/space_setting_switch_section.dart';

class SoundboardSwitchSection extends StatelessWidget {
  const SoundboardSwitchSection({super.key});

  @override
  Widget build(BuildContext context) => SpaceSettingSwitchSection(
    title: 'Calls',
    // The first section under a phone's app bar, as in SettingsCatalogCard.
    topGap: MediaQuery.sizeOf(context).width < kCompactWidth
        ? AppSpacing.s8
        : kSettingsSectionTopGap,
    label: 'Soundboard in calls',
    description: 'When off, the clips stay but nobody can play them.',
    semanticLabel: 'Soundboard in calls',
    whatFailed: 'change the soundboard',
    read: (settings) => settings.soundboardEnabled,
    update: (enabled) => SpaceSettingsUpdate(soundboardEnabled: enabled),
  );
}
