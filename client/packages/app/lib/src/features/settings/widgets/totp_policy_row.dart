// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What this deployment asks of a second factor: the operator's own choice,
/// beside [JoinPolicyRow] since both are `/space/settings` and both are one row
/// with no screen of their own.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/space_settings.dart';
import '../../../widgets/run_guarded.dart';
import 'settings_select_row.dart';
import '../providers/settings_actions.dart';

const _rowLabel = 'Two-factor authentication';

/// `off` is worded as "nobody new" rather than "off", because it does not turn
/// an existing factor off and a label saying otherwise would be a lie an
/// operator acts on.
const _choices = [
  SettingsChoice(value: api.TotpPolicy.off, label: 'Nobody new can turn it on'),
  SettingsChoice(value: api.TotpPolicy.optional, label: 'Anyone who wants to'),
  SettingsChoice(
    value: api.TotpPolicy.requiredForElevated,
    label: 'Required of admins',
  ),
];

class TotpPolicyRow extends ConsumerStatefulWidget {
  const TotpPolicyRow({super.key});

  @override
  ConsumerState<TotpPolicyRow> createState() => _TotpPolicyRowState();
}

class _TotpPolicyRowState extends ConsumerState<TotpPolicyRow>
    with GuardedActionState<TotpPolicyRow> {
  bool _saving = false;

  /// Only the second-factor field is sent, so this row cannot change the join
  /// policy even when its snapshot of it is stale.
  Future<void> _set(api.TotpPolicy policy) async {
    setState(() => _saving = true);
    final ok = await guard(
      whatFailed: 'change the two-factor policy',
      action: () => ref
          .read(settingsActionsProvider)
          .setSpaceSettings(api.SpaceSettingsUpdate(totpPolicy: policy)),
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
            leading: Icon(AppIcons.shield),
            meta: 'Loading…',
          ),
          // A fixed sentence, never the exception itself; see `JoinPolicyRow`.
          error: (e, _) => Padding(
            padding: const EdgeInsets.all(AppSpacing.s8),
            child: AppErrorState(
              message: 'Could not load the two-factor policy.',
              onRetry: () => ref.invalidate(spaceSettingsProvider),
            ),
          ),
          // Stacks the value under the title where one line cannot hold both.
          data: (loaded) => SettingsSelectRow<api.TotpPolicy>(
            label: _rowLabel,
            leading: const Icon(AppIcons.shield),
            value: loaded.totpPolicy,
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
