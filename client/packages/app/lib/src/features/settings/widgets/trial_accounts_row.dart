// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Whether invites that allow it may create passwordless trial accounts: one
/// switch in the Joining card, beside [JoinPolicyRow].
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';
import 'settings_toggle_row.dart';

const trialAccountsLabel = 'Trial accounts';

class TrialAccountsRow extends ConsumerStatefulWidget {
  const TrialAccountsRow({super.key});

  @override
  ConsumerState<TrialAccountsRow> createState() => _TrialAccountsRowState();
}

class _TrialAccountsRowState extends ConsumerState<TrialAccountsRow>
    with GuardedActionState<TrialAccountsRow> {
  bool _saving = false;

  Future<void> _set(bool on) async {
    setState(() => _saving = true);
    final ok = await guard(
      whatFailed: 'change trial accounts',
      action: () => ref
          .read(settingsActionsProvider)
          .setSpaceSettings(api.SpaceSettingsUpdate(trialAccounts: on)),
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
            label: trialAccountsLabel,
            leading: Icon(AppIcons.members),
            meta: 'Loading…',
          ),
          error: (e, _) => Padding(
            padding: const EdgeInsets.all(AppSpacing.s8),
            child: AppErrorState(
              message: 'Could not load trial accounts.',
              onRetry: () => ref.invalidate(spaceSettingsProvider),
            ),
          ),
          data: (loaded) => SettingsToggleRow(
            label: trialAccountsLabel,
            description:
                'Let invites that allow it start with a username only.',
            semanticLabel: trialAccountsLabel,
            value: loaded.trialAccounts,
            onChanged: _saving ? null : _set,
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
