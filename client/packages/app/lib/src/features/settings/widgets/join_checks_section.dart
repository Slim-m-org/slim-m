// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a new person has to do before they are in, beside the rules.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/load_error_block.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/join_checks_provider.dart';
import 'settings_section_header.dart';
import 'settings_select_row.dart';
import 'settings_toggle_row.dart';

const _returningChoices = [
  SettingsChoice(value: api.ReturningCheck.auto, label: 'When anyone can join'),
  SettingsChoice(value: api.ReturningCheck.on, label: 'Always'),
  SettingsChoice(
    value: api.ReturningCheck.off,
    label: 'Never',
    isDefault: true,
  ),
];

class JoinChecksSection extends ConsumerStatefulWidget {
  const JoinChecksSection({super.key});

  @override
  ConsumerState<JoinChecksSection> createState() => _JoinChecksSectionState();
}

class _JoinChecksSectionState extends ConsumerState<JoinChecksSection>
    with GuardedActionState<JoinChecksSection> {
  bool _isSaving = false;

  Future<void> _save({
    bool? approval,
    bool? inviteCounts,
    api.ReturningCheck? returning,
    bool? knownAccount,
    bool? email,
  }) async {
    if (_isSaving) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _isSaving = true);
    await guard(
      whatFailed: 'change what new people are asked',
      action: () => saveJoinChecks(
        container,
        approval: approval,
        inviteCounts: inviteCounts,
        returning: returning,
        knownAccount: knownAccount,
        email: email,
      ),
    );
    if (mounted) setState(() => _isSaving = false);
  }

  @override
  Widget build(BuildContext context) {
    final loaded = ref.watch(joinChecksProvider);
    final checks = loaded.valueOrNull;
    if (checks == null && !loaded.hasError) return const SizedBox.shrink();
    return SettingsSectionCard(
      title: 'New people',
      children: [
        if (checks == null)
          LoadErrorBlock(
            message: 'Could not load what new people are asked.',
            onRetry: () => ref.invalidate(joinChecksProvider),
          )
        else
          ..._rows(checks),
        if (actionError case final error?)
          Padding(
            padding: const EdgeInsets.all(AppSpacing.s12),
            child: AppErrorState(message: error, onDismiss: clearActionError),
          ),
      ],
    );
  }

  List<Widget> _rows(api.JoinChecks checks) => [
    _toggle(
      label: 'Approve new people',
      description: 'Somebody has to let each new person in.',
      value: checks.approval,
      onChanged: (on) => _save(approval: on),
    ),
    if (checks.approval)
      _toggle(
        label: 'Invited people skip the approval',
        description: 'When whoever invited them may let people in.',
        value: checks.inviteCounts,
        onChanged: (on) => _save(inviteCounts: on),
      ),
    SettingsSelectRow<api.ReturningCheck>(
      label: 'Check for banned people',
      description: 'Whoever may be one of them waits to be let in.',
      value: checks.returning,
      choices: _returningChoices,
      onChanged: (check) => unawaited(_save(returning: check)),
    ),
    // Shown while on even if it cannot be offered any more, so it can be turned off.
    if (checks.knownAccountAvailable || checks.knownAccount)
      _toggle(
        label: 'Require an old account',
        description: 'New people link the account they had before the move.',
        value: checks.knownAccount,
        onChanged: (on) => _save(knownAccount: on),
      ),
    if (checks.emailAvailable || checks.email)
      _toggle(
        label: 'Require an email address',
        description: 'New people confirm it with a code.',
        value: checks.email,
        onChanged: (on) => _save(email: on),
      ),
    if (checks.email && checks.emailFailing)
      const Padding(
        padding: EdgeInsets.all(AppSpacing.s12),
        child: AppErrorState(
          message: 'The last email could not be sent. Check the mail server.',
        ),
      ),
  ];

  Widget _toggle({
    required String label,
    required String description,
    required bool value,
    required Future<void> Function(bool on) onChanged,
  }) => SettingsToggleRow(
    label: label,
    description: description,
    semanticLabel: label,
    value: value,
    onChanged: _isSaving ? null : (on) => unawaited(onChanged(on)),
  );
}
