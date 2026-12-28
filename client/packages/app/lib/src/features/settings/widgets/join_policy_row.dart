// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Who can join this Space: the one Space setting with no screen of its own.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import 'settings_select_row.dart';
import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';

const _rowLabel = 'Who can join';

const _choices = [
  SettingsChoice(value: api.JoinPolicy.invite, label: 'People with an invite'),
  SettingsChoice(value: api.JoinPolicy.open, label: 'Anyone with the address'),
];

class JoinPolicyRow extends ConsumerStatefulWidget {
  const JoinPolicyRow({super.key});

  @override
  ConsumerState<JoinPolicyRow> createState() => _JoinPolicyRowState();
}

class _JoinPolicyRowState extends ConsumerState<JoinPolicyRow>
    with GuardedActionState<JoinPolicyRow> {
  bool _saving = false;

  Future<void> _set(api.JoinPolicy policy) async {
    setState(() => _saving = true);
    final ok = await guard(
      whatFailed: 'change who can join',
      action: () => ref
          .read(settingsActionsProvider)
          .setSpaceSettings(api.SpaceSettingsUpdate(joinPolicy: policy)),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) ref.invalidate(spaceSettingsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(spaceSettingsProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        settings.when(
          loading: () => const AppListRow(
            label: _rowLabel,
            leading: Icon(AppIcons.members),
            meta: 'Loading…',
          ),
          // A fixed sentence, never the exception itself: a raw parse error
          // was rendering Dart type names into this row, which reads as a
          // crash and tells nobody anything actionable.
          error: (e, _) => Padding(
            padding: const EdgeInsets.all(AppSpacing.s8),
            child: AppErrorState(
              message: 'Could not load who can join.',
              onRetry: () => ref.invalidate(spaceSettingsProvider),
            ),
          ),
          data: (loaded) => SettingsSelectRow<api.JoinPolicy>(
            label: _rowLabel,
            leading: const Icon(AppIcons.members),
            value: loaded.joinPolicy,
            choices: _choices,
            onChanged: (chosen) {
              if (!_saving) unawaited(_set(chosen));
            },
          ),
        ),
        if (actionError != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s16,
              0,
              AppSpacing.s16,
              AppSpacing.s8,
            ),
            child: AppErrorState(
              message: actionError!,
              onDismiss: clearActionError,
            ),
          ),
      ],
    );
  }
}
