// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What a new person has to do before they are in, beside the rules: one row
/// for each check the server can make.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../providers/join_checks_provider.dart';
import 'optimistic_setting_row.dart';
import 'settings_select_row.dart';
import 'settings_toggle_row.dart';

const checkForBannedLabel = 'Check for banned people';
const requireOldAccountLabel = 'Require an old account';
const requireEmailLabel = 'Require an email address';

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

/// Whether somebody has to let new people in, and who is let off.
List<Widget> approvalRows(api.JoinChecks checks) => [
  _CheckRow(
    label: 'Approve new people',
    description: 'New members wait for approval.',
    read: (checks) => checks.approval,
    write: (container, on) => saveJoinChecks(container, approval: on),
  ),
  if (checks.approval)
    _CheckRow(
      label: 'Invited people skip the approval',
      description: 'If the inviter can approve members.',
      read: (checks) => checks.inviteCounts,
      write: (container, on) => saveJoinChecks(container, inviteCounts: on),
    ),
];

/// The checks most Spaces leave alone. One that cannot be offered any more
/// stays while it is on, so it can be turned off.
List<Widget> rareCheckRows(api.JoinChecks checks) => [
  const ReturningCheckRow(),
  if (checks.knownAccountAvailable || checks.knownAccount)
    _CheckRow(
      label: requireOldAccountLabel,
      description: 'New members link their account from before the move.',
      read: (checks) => checks.knownAccount,
      write: (container, on) => saveJoinChecks(container, knownAccount: on),
    ),
  if (checks.emailAvailable || checks.email)
    _CheckRow(
      label: requireEmailLabel,
      description: 'New people confirm it with a code.',
      read: (checks) => checks.email,
      write: (container, on) => saveJoinChecks(container, email: on),
    ),
  if (hasFailingMail(checks))
    const Padding(
      padding: EdgeInsets.all(AppSpacing.s12),
      child: AppErrorState(
        message: 'The last email could not be sent. Check the mail server.',
      ),
    ),
];

/// How many of [rareCheckRows] ask new people something today.
int rareChecksOn(api.JoinChecks checks) => [
  checks.returningActive,
  checks.knownAccount,
  checks.email,
].where((isOn) => isOn).length;

/// Nobody new gets their code while this lasts.
bool hasFailingMail(api.JoinChecks checks) =>
    checks.email && checks.emailFailing;

class ReturningCheckRow extends StatelessWidget {
  const ReturningCheckRow({super.key});

  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<api.JoinChecks?, api.ReturningCheck>(
        source: joinChecksProvider,
        read: (checks) => checks?.returning,
        write: (container, _, check) =>
            saveJoinChecks(container, returning: check),
        whatFailed: _whatFailed,
        row: (value, onChanged) => SettingsSelectRow<api.ReturningCheck>(
          label: checkForBannedLabel,
          description: 'Possible matches wait for approval.',
          value: value,
          choices: _returningChoices,
          enabled: onChanged != null,
          onChanged: (check) => onChanged?.call(check),
        ),
      );
}

class _CheckRow extends StatelessWidget {
  /// Keyed by its label: a row that comes or goes above it must not take its state.
  _CheckRow({
    required this.label,
    required this.description,
    required this.read,
    required this.write,
  }) : super(key: ValueKey(label));

  final String label;
  final String description;
  final bool Function(api.JoinChecks checks) read;
  final Future<void> Function(ProviderContainer container, bool on) write;

  @override
  Widget build(BuildContext context) =>
      OptimisticSettingRow<api.JoinChecks?, bool>(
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
