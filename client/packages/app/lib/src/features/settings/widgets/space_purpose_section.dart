// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Space settings > Customize: what the Space is for. A new answer changes nothing by itself; it offers what such a Space starts with.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/server_info.dart';
import '../../../space_starting_values.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';
import 'settings_detail_row.dart';
import 'settings_save_feedback.dart';
import 'settings_section_header.dart';
import 'settings_segmented_row.dart';
import 'settings_select_row.dart';

class SpacePurposeSection extends ConsumerStatefulWidget {
  const SpacePurposeSection({super.key});

  @override
  ConsumerState<SpacePurposeSection> createState() =>
      _SpacePurposeSectionState();
}

class _SpacePurposeSectionState extends ConsumerState<SpacePurposeSection>
    with GuardedActionState<SpacePurposeSection> {
  /// The answer just given here, whose starting values are on offer until one is passed on.
  SpacePurpose? _offering;
  bool _saving = false;

  Future<void> _write(SpaceSettingsUpdate update, String whatFailed) async {
    if (_saving) return;
    setState(() => _saving = true);
    final container = ProviderScope.containerOf(context, listen: false);
    await guard(
      whatFailed: whatFailed,
      action: () async {
        await container.read(settingsActionsProvider).setSpaceSettings(update);
        container.invalidate(serverInfoProvider);
        container.invalidate(spaceSettingsProvider);
        await container.read(spaceSettingsProvider.future);
      },
    );
    if (mounted) setState(() => _saving = false);
  }

  void _choose(SpacePurpose? purpose) {
    if (purpose == null) return;
    setState(() => _offering = purpose);
    unawaited(
      _write(SpaceSettingsUpdate(purpose: purpose), 'change what it is for'),
    );
  }

  @override
  Widget build(BuildContext context) {
    final known = ref.watch(
      serverInfoProvider.select(
        (info) => info.valueOrNull?.supportsSpacePurpose ?? false,
      ),
    );
    final settings = ref.watch(spaceSettingsProvider).valueOrNull;
    if (!known || settings == null) return const SizedBox.shrink();
    final offering = settings.purpose == _offering ? _offering : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSectionCard(
          children: [
            SettingsSegmentedRow<SpacePurpose?>(
              label: 'What this Space is for',
              description: 'Changes no setting by itself.',
              value: settings.purpose,
              choices: const [
                SettingsChoice(value: SpacePurpose.friends, label: 'Friends'),
                SettingsChoice(value: SpacePurpose.work, label: 'Work'),
              ],
              onChanged: _choose,
            ),
            if (offering != null)
              for (final value in startingDifferences(settings, offering))
                _offer(offering, value),
          ],
        ),
        SettingsSaveFeedback(
          tick: 0,
          error: actionError,
          onDismissError: clearActionError,
        ),
      ],
    );
  }

  Widget _offer(SpacePurpose purpose, StartingValue value) {
    final turnsOn = value.startsAt(purpose);
    final who = switch (purpose) {
      SpacePurpose.friends => 'friends',
      SpacePurpose.work => 'work',
    };
    return SettingsActionRow(
      message:
          '${value.label} is ${turnsOn ? 'off' : 'on'}. '
          'A new Space for $who starts with it ${turnsOn ? 'on' : 'off'}.',
      action: AppButton(
        label: turnsOn ? 'Turn on' : 'Turn off',
        semanticLabel: '${turnsOn ? 'Turn on' : 'Turn off'}: ${value.label}',
        size: AppButtonSize.sm,
        onPressed: _saving
            ? null
            : () => unawaited(
                _write(
                  startingUpdate(purpose, values: [value], names: false),
                  'change this setting',
                ),
              ),
      ),
    );
  }
}
