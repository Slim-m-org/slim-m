// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How long a new account is held back: one choice in the Joining card.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../providers/settings_actions.dart';
import '../providers/space_settings.dart';
import 'settings_select_row.dart';

const newAccountLimitsLabel = 'New account limits';
const newAccountLimitsDescription =
    'Hold back links, files and new private messages from new accounts.';

/// The choice that follows who may join, which no length of time stands for.
const _automatic = -1;

const _choices = [
  SettingsChoice(value: _automatic, label: 'Automatic'),
  SettingsChoice(value: 0, label: 'Off'),
  SettingsChoice(value: 3600, label: '1 hour'),
  SettingsChoice(value: 86400, label: '1 day'),
  SettingsChoice(value: 259200, label: '3 days'),
  SettingsChoice(value: 604800, label: '7 days'),
];

class NewAccountLimitRow extends ConsumerStatefulWidget {
  const NewAccountLimitRow({super.key});

  @override
  ConsumerState<NewAccountLimitRow> createState() => _NewAccountLimitRowState();
}

class _NewAccountLimitRowState extends ConsumerState<NewAccountLimitRow>
    with GuardedActionState<NewAccountLimitRow> {
  bool _saving = false;

  Future<void> _set(int seconds) async {
    if (_saving) return;
    setState(() => _saving = true);
    final ok = await guard(
      whatFailed: 'change the new account limits',
      action: () => ref
          .read(settingsActionsProvider)
          .setSpaceSettings(
            api.SpaceSettingsUpdate(
              newAccountLimitSeconds: seconds == _automatic ? null : seconds,
              newAccountLimitAutomatic: seconds == _automatic,
            ),
          ),
    );
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) ref.invalidate(spaceSettingsProvider);
  }

  @override
  Widget build(BuildContext context) {
    // A server without the limits sends nothing, and gets no row; a failed load is the card's to say.
    final settings = ref.watch(spaceSettingsProvider).valueOrNull;
    final seconds = settings?.newAccountLimitSeconds;
    if (seconds == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSelectRow<int>(
          label: newAccountLimitsLabel,
          description: newAccountLimitsDescription,
          value: settings!.newAccountLimitAutomatic ? _automatic : seconds,
          choices: _choices,
          enabled: !_saving,
          onChanged: _set,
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
