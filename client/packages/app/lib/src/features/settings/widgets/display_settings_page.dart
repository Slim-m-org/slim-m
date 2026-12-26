// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// More display options: how messages look, with their live preview (decision
/// 0062), and the clock, motion and channel list choices few people change.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../channels/providers/dm_list.dart';
import '../providers/display_density.dart';
import '../providers/display_preferences.dart';
import 'display_density_preview.dart';
import 'personal_module_toggle.dart';
import 'settings_control_column.dart';
import 'settings_section_header.dart';
import 'settings_segmented_row.dart';
import 'settings_select_row.dart';
import 'settings_slider_row.dart';
import 'settings_sub_pages.dart';

SettingsSubPage displaySubPage() => SettingsSubPage(
  id: 'display',
  title: 'More display options',
  backLabel: 'Back to Appearance',
  urlId: 'display',
  builder: (_) => const DisplaySettingsPage(),
);

class DisplaySettingsPage extends ConsumerWidget {
  const DisplaySettingsPage({super.key});

  static const Key spacingSliderKey = Key('group_spacing_slider');

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsControlColumn(
    child: ListView(
      padding: EdgeInsets.only(bottom: SettingsSubPages.bottomInsetOf(context)),
      children: [_messages(context, ref), _general(ref)],
    ),
  );

  Widget _messages(BuildContext context, WidgetRef ref) {
    final density = ref.watch(messageDensityControllerProvider);
    final spacing = ref.watch(groupSpacingControllerProvider);
    final marker = ref.watch(continuationMarkerControllerProvider);

    return SettingsSectionCard(
      title: 'Messages',
      children: [
        DisplayDensityPreview(
          density: density,
          groupSpacing: spacing,
          marker: marker,
          reactionScale: ref
              .watch(reactionSizeControllerProvider)
              .scaleFor(MediaQuery.sizeOf(context).width),
        ),
        SettingsSliderRow(
          sliderKey: spacingSliderKey,
          label: 'Space between groups',
          valueLabel: '$spacing px',
          value: spacing.toDouble(),
          min: groupSpacingSteps.first.toDouble(),
          max: groupSpacingSteps.last.toDouble(),
          minLabel: '${groupSpacingSteps.first} px',
          maxLabel: '${groupSpacingSteps.last} px',
          divisions: groupSpacingSteps.length - 1,
          onChanged: (v) => ref
              .read(groupSpacingControllerProvider.notifier)
              .select(v.round()),
        ),
        SettingsSegmentedRow<ContinuationMarker>(
          label: 'Thread lines',
          value: marker,
          choices: [
            for (final option in ContinuationMarker.values)
              SettingsChoice(value: option, label: _markerLabel(option)),
          ],
          onChanged: (next) => ref
              .read(continuationMarkerControllerProvider.notifier)
              .select(next),
        ),
        SettingsSegmentedRow<ReactionSize>(
          label: 'Reaction size',
          description: 'How large reactions and their emoji look.',
          value: ref.watch(reactionSizeControllerProvider),
          choices: [
            for (final option in ReactionSize.values)
              SettingsChoice(value: option, label: _reactionLabel(option)),
          ],
          onChanged: (next) =>
              ref.read(reactionSizeControllerProvider.notifier).select(next),
        ),
        const PersonalModuleToggle(ModuleDisplayKind.memberBadges),
        const PersonalModuleToggle(ModuleDisplayKind.profileSections),
      ],
    );
  }

  Widget _general(WidgetRef ref) {
    final timeFormat = ref.watch(timeFormatControllerProvider);
    final motion = ref.watch(motionPreferenceControllerProvider);
    final dmRows = ref.watch(railDmRowsControllerProvider);
    return SettingsSectionCard(
      title: 'General',
      children: [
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

  String _markerLabel(ContinuationMarker m) => switch (m) {
    ContinuationMarker.none => 'None',
    ContinuationMarker.clean => 'Clean',
    ContinuationMarker.tree => 'Tree',
  };

  String _reactionLabel(ReactionSize s) => switch (s) {
    ReactionSize.small => 'Small',
    ReactionSize.normal => 'Default',
    ReactionSize.large => 'Large',
    ReactionSize.extraLarge => 'Extra large',
  };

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
