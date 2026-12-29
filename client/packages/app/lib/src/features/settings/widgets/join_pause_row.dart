// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Closing the door for a while, without touching how people join otherwise.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/run_guarded.dart';
import '../providers/join_gate_providers.dart';
import '../providers/settings_actions.dart';
import 'settings_toggle_row.dart';

const _label = 'Pause new members';

class JoinPauseRow extends ConsumerStatefulWidget {
  const JoinPauseRow({super.key});

  @override
  ConsumerState<JoinPauseRow> createState() => _JoinPauseRowState();
}

class _JoinPauseRowState extends ConsumerState<JoinPauseRow>
    with GuardedActionState<JoinPauseRow> {
  bool _isSaving = false;

  Future<void> _set(api.JoinGate gate, bool isPaused) async {
    setState(() => _isSaving = true);
    final ok = await guard(
      whatFailed: 'pause new members',
      action: () => ref
          .read(settingsActionsProvider)
          .setJoinGate(
            api.JoinGate(
              enabled: gate.enabled,
              rules: gate.rules,
              rulesChannelId: gate.rulesChannelId,
              joinsPaused: isPaused,
            ),
          ),
    );
    if (!mounted) return;
    setState(() => _isSaving = false);
    if (ok) ref.invalidate(joinGateProvider);
  }

  @override
  Widget build(BuildContext context) {
    // A failed load is said by the rules card, which reads the same answer.
    final gate = ref.watch(joinGateProvider).valueOrNull;
    if (gate == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsToggleRow(
          label: _label,
          description: 'Nobody new can join, even with an invite.',
          semanticLabel: _label,
          value: gate.joinsPaused,
          onChanged: _isSaving ? null : (on) => _set(gate, on),
        ),
        if (actionError case final error?)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.s16,
              0,
              AppSpacing.s16,
              AppSpacing.s8,
            ),
            child: AppErrorState(message: error, onDismiss: clearActionError),
          ),
      ],
    );
  }
}
