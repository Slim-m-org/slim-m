// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Changing your own password, under Account and security. Needs the current
/// password, and a current code while two-factor is on; signs the other
/// devices out and keeps this one.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import 'change_password_sheet.dart';
import 'reauth_sheet.dart' show reauthFailure;
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_notice.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/providers/settings_actions.dart';
import '../../space_list/providers/space_list_providers.dart';

class ChangePasswordSection extends ConsumerStatefulWidget {
  const ChangePasswordSection({super.key, this.embedded = false});

  /// Rows only, for the Sign-in card that also holds two-factor.
  final bool embedded;

  @override
  ConsumerState<ChangePasswordSection> createState() =>
      _ChangePasswordSectionState();
}

class _ChangePasswordSectionState extends ConsumerState<ChangePasswordSection> {
  String? _loadError;
  bool _changed = false;

  Future<void> _open() async {
    final bool needsCode;
    try {
      needsCode =
          (await ref.read(settingsActionsProvider).totpStatus()).enabled;
    } on api.ApiException catch (e, stack) {
      final said = reportFailureSentence(
        api.LogTag.auth,
        'check whether a two-factor code is needed',
        e,
        stack,
      );
      if (mounted) setState(() => _loadError = said);
      return;
    }
    if (!mounted) return;
    setState(() {
      _loadError = null;
      _changed = false;
    });
    final done = await showChangePasswordSheet(
      context,
      askForCode: needsCode,
      onSubmit: _submit,
    );
    if (done == true && mounted) setState(() => _changed = true);
  }

  Future<String?> _submit(String current, String next, String? code) async {
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await ref
          .read(settingsActionsProvider)
          .changePassword(
            currentPassword: current,
            newPassword: next,
            code: code,
          );
      await notePasswordChanged(container.read, current: current, next: next);
      return null;
    } on api.ApiException catch (e, stack) {
      api.reportFailure(api.LogTag.auth, 'change the password', e, stack);
      return reauthFailure(
        e,
        'change the password',
        askedForCode: code != null,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows();
    if (widget.embedded) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      );
    }
    return SettingsSectionCard(
      title: 'Password',
      description: 'Changing it signs out your other devices.',
      children: [Column(children: rows)],
    );
  }

  List<Widget> _rows() => [
    SettingsDetailRow(
      icon: AppIcons.changePassword,
      title: 'Password',
      detail: 'Changing it signs out your other devices.',
      trailing: AppButton(
        label: 'Change',
        size: AppButtonSize.sm,
        semanticLabel: 'Change password',
        onPressed: _open,
      ),
    ),
    if (_changed) const SettingsNotice(message: 'Password changed.'),
    if (_loadError case final error?)
      Padding(
        padding: const EdgeInsets.all(AppSpacing.s16),
        child: AppErrorState(
          message: 'Could not start the change.',
          detail: error,
          onRetry: _open,
          onDismiss: () => setState(() => _loadError = null),
        ),
      ),
  ];
}
