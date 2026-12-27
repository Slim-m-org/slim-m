// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The appearance pane: the theme, then text and layout. What is chosen once
/// and forgotten is a page further, under More display options.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/display_density.dart';
import '../providers/display_preferences.dart';
import 'appearance_theme_card.dart';
import 'display_settings_page.dart';
import 'settings_control_column.dart';
import 'settings_detail_row.dart';
import 'settings_section_header.dart';
import 'settings_segmented_row.dart';
import 'settings_select_row.dart';
import 'settings_slider_row.dart';
import 'settings_sub_pages.dart';
import 'settings_toggle_row.dart';

class AppearanceSettingsSection extends ConsumerWidget {
  const AppearanceSettingsSection({super.key});

  static const Key scaleSliderKey = Key('ui_scale_slider');
  static const Key moreKey = Key('appearance-more-display');

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsControlColumn(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [const AppearanceThemeCard(), _textAndLayout(context, ref)],
    ),
  );

  Widget _textAndLayout(BuildContext context, WidgetRef ref) {
    final scale = ref.watch(uiScaleControllerProvider);
    final density = ref.watch(messageDensityControllerProvider);
    return SettingsSectionCard(
      title: 'Text and layout',
      children: [
        SettingsSliderRow(
          sliderKey: scaleSliderKey,
          label: 'Interface size',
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
        SettingsSegmentedRow<AppDensity>(
          label: 'Message density',
          value: density,
          choices: [
            for (final option in AppDensity.values)
              SettingsChoice(value: option, label: _label(option)),
          ],
          onChanged: (next) =>
              ref.read(messageDensityControllerProvider.notifier).select(next),
        ),
        SettingsToggleRow(
          label: 'High contrast',
          description: 'Stronger text and borders, without the picture.',
          value: ref.watch(highContrastControllerProvider),
          semanticLabel: 'High contrast',
          onChanged: (next) =>
              ref.read(highContrastControllerProvider.notifier).select(next),
        ),
        SettingsDetailRow(
          key: moreKey,
          title: 'More display options',
          detail: 'Messages, clock, motion and reactions.',
          trailing: Icon(
            AppIcons.chevronRight,
            size: AppSizes.icon16,
            color: Theme.of(context).extension<AppTokens>()!.textSecondary,
          ),
          onTap: () => SettingsSubPages.of(context).push(displaySubPage()),
        ),
      ],
    );
  }

  String _label(AppDensity d) => switch (d) {
    AppDensity.compact => 'Compact',
    AppDensity.normal => 'Default',
    AppDensity.spacious => 'Spacious',
  };
}
