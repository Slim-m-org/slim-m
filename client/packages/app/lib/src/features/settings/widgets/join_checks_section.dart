// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a new person has to do before they are in, beside the rules.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/load_error_block.dart';
import '../providers/join_checks_provider.dart';
import 'optimistic_setting_row.dart';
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

const _whatFailed = 'change what new people are asked';

class JoinChecksSection extends ConsumerWidget {
  const JoinChecksSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
      ],
    );
  }

  List<Widget> _rows(api.JoinChecks checks) => [
    _toggle(
      label: 'Approve new people',
      description: 'Somebody has to let each new person in.',
      read: (checks) => checks.approval,
      write: (container, on) => saveJoinChecks(container, approval: on),
    ),
    if (checks.approval)
      _toggle(
        label: 'Invited people skip the approval',
        description: 'When whoever invited them may let people in.',
        read: (checks) => checks.inviteCounts,
        write: (container, on) => saveJoinChecks(container, inviteCounts: on),
      ),
    OptimisticSettingRow<api.JoinChecks?, api.ReturningCheck>(
      source: joinChecksProvider,
      read: (checks) => checks?.returning,
      write: (container, _, check) =>
          saveJoinChecks(container, returning: check),
      whatFailed: _whatFailed,
      row: (value, onChanged) => SettingsSelectRow<api.ReturningCheck>(
        label: 'Check for banned people',
        description: 'Whoever may be one of them waits to be let in.',
        value: value,
        choices: _returningChoices,
        enabled: onChanged != null,
        onChanged: (check) => onChanged?.call(check),
      ),
    ),
    // Shown while on even if it cannot be offered any more, so it can be turned off.
    if (checks.knownAccountAvailable || checks.knownAccount)
      _toggle(
        label: 'Require an old account',
        description: 'New people link the account they had before the move.',
        read: (checks) => checks.knownAccount,
        write: (container, on) => saveJoinChecks(container, knownAccount: on),
      ),
    if (checks.emailAvailable || checks.email)
      _toggle(
        label: 'Require an email address',
        description: 'New people confirm it with a code.',
        read: (checks) => checks.email,
        write: (container, on) => saveJoinChecks(container, email: on),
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
    required bool Function(api.JoinChecks checks) read,
    required Future<void> Function(ProviderContainer container, bool on) write,
  }) => OptimisticSettingRow<api.JoinChecks?, bool>(
    key: ValueKey(label),
    source: joinChecksProvider,
    read: (checks) => checks == null ? null : read(checks),
    write: (container, _, on) => write(container, on),
    whatFailed: _whatFailed,
    row: (value, onChanged) => SettingsToggleRow(
      label: label,
      description: description,
      semanticLabel: label,
      value: value,
      onChanged: onChanged,
    ),
  );
}
