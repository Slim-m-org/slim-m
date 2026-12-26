// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The appearance pane: the theme and high contrast, the background, text and
/// layout, then the message display controls.
///
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channels/providers/dm_list.dart';
import '../providers/display_density.dart';
import '../providers/display_preferences.dart';
import 'appearance_theme_card.dart';
import 'background_settings_card.dart';
import 'display_settings_section.dart';
import 'settings_control_column.dart';
import 'settings_section_header.dart';
import 'settings_segmented_row.dart';
import 'settings_select_row.dart';
import 'settings_slider_row.dart';
import 'theme_screens_draft.dart';

class AppearanceSettingsSection extends ConsumerWidget {
  const AppearanceSettingsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final draft = ref.watch(themeScreensDraftProvider);
    if (draft != null) return AppearanceDraft(data: draft);
    return SettingsControlColumn(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const AppearanceThemeCard(),
          const BackgroundSettingsCard(),
          _textAndLayoutCard(ref),
          const DisplaySettingsSection(),
        ],
      ),
    );
  }

  Widget _textAndLayoutCard(WidgetRef ref) {
    final scale = ref.watch(uiScaleControllerProvider);
    final timeFormat = ref.watch(timeFormatControllerProvider);
    final motion = ref.watch(motionPreferenceControllerProvider);
    final dmRows = ref.watch(railDmRowsControllerProvider);

    return SettingsSectionCard(
      title: 'Text and layout',
      children: [
        SettingsSliderRow(
          sliderKey: DisplaySettingsSection.scaleSliderKey,
          label: 'Interface scale',
          valueLabel: '$scale%',
          value: scale.toDouble(),
          min: uiScaleMin.toDouble(),
          max: uiScaleMax.toDouble(),
          minLabel: '$uiScaleMin%',
          maxLabel: '$uiScaleMax%',
          divisions: (uiScaleMax - uiScaleMin) ~/ uiScaleStep,
          onChanged: (v) =>
              ref.read(uiScaleControllerProvider.notifier).select(v.round()),
        ),
        SettingsSliderRow(
          label: 'Direct messages shown',
          description: 'How many recent conversations the channel list shows.',
          valueLabel: dmRows == railDmRowsAll ? 'All' : '$dmRows',
          value: dmRows.toDouble(),
          min: 1,
          max: railDmRowsAll.toDouble(),
          minLabel: '1',
          maxLabel: 'All',
          divisions: railDmRowsAll - 1,
          onChanged: (v) =>
              ref.read(railDmRowsControllerProvider.notifier).select(v.round()),
        ),
        SettingsSegmentedRow<TimeFormatPreference>(
          label: 'Clock',
          value: timeFormat,
          choices: [
            for (final option in TimeFormatPreference.values)
              SettingsChoice(value: option, label: _timeFormatLabel(option)),
          ],
          onChanged: (next) =>
              ref.read(timeFormatControllerProvider.notifier).select(next),
        ),
        SettingsSegmentedRow<MotionOverride>(
          label: 'Motion',
          value: motion,
          choices: [
            for (final option in MotionOverride.values)
              SettingsChoice(value: option, label: _motionLabel(option)),
          ],
          onChanged: (next) => ref
              .read(motionPreferenceControllerProvider.notifier)
              .select(next),
        ),
      ],
    );
  }

  String _timeFormatLabel(TimeFormatPreference pref) => switch (pref) {
    TimeFormatPreference.system => 'System',
    TimeFormatPreference.h12 => '12-hour',
    TimeFormatPreference.h24 => '24-hour',
  };

  String _motionLabel(MotionOverride choice) => switch (choice) {
    MotionOverride.system => 'System',
    MotionOverride.alwaysReduce => 'Reduced',
    MotionOverride.neverReduce => 'Full',
  };
}
