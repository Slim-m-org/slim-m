// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The member's side of "This was me": what became of the request, with the
/// one thing left to do about it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../widgets/run_guarded.dart';
import '../../members/widgets/member_picker.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../providers/claim_requests.dart';
import '../providers/move_server.dart';

class ClaimRequestRow extends ConsumerStatefulWidget {
  const ClaimRequestRow({super.key, this.person});

  /// Whose card this is on; null to choose somebody.
  final api.UserProfile? person;

  @override
  ConsumerState<ClaimRequestRow> createState() => _ClaimRequestRowState();
}

class _ClaimRequestRowState extends ConsumerState<ClaimRequestRow>
    with GuardedActionState<ClaimRequestRow> {
  bool _busy = false;

  Future<void> _run(
    String whatFailed,
    Future<void> Function(ClaimRequestActions actions) action,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    await guard(
      whatFailed: whatFailed,
      action: () => action(container.read(claimRequestActionsProvider)),
    );
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _ask() async {
    final person =
        widget.person ??
        await pickMember(
          context,
          title: 'Who were you?',
          placeholder: 'Search copied people',
          emptyMessage: 'Nobody waits to be claimed.',
          source: copiedPeopleProvider.call,
        );
    if (person == null || !mounted) return;
    await _run('ask for the messages', (actions) => actions.ask(person.id));
  }

  void _close() =>
      unawaited(_run('close the request', (actions) => actions.close()));

  @override
  Widget build(BuildContext context) {
    final request = ref.watch(myClaimsProvider).valueOrNull?.request;
    final person = widget.person;
    final isAboutThisOne = person == null || request?.personId == person.id;
    final isWaiting = request?.state == api.ClaimRequestState.waiting;
    if (request == null || !isAboutThisOne && !isWaiting) {
      return _row(
        title: 'This was me',
        detail: person == null
            ? 'Say who you were. An administrator confirms it when they have '
                  'time.'
            : 'An administrator confirms it when they have time.',
        button: person == null ? 'Choose' : 'Ask',
        label: person == null
            ? 'Choose who you were'
            : 'Ask for the messages of ${person.displayName}',
        onPressed: () => unawaited(_ask()),
      );
    }
    final name = request.displayName;
    final (title, detail) = switch (request.state) {
      api.ClaimRequestState.waiting => (
        'You asked to be $name',
        'Waiting for an administrator. Nothing changes until they answer.',
      ),
      api.ClaimRequestState.accepted => (
        claimAnswerTitle(request.state)!,
        sentenceCase('An administrator confirmed that you were $name'),
      ),
      api.ClaimRequestState.declined => (
        claimAnswerTitle(request.state)!,
        '${sentenceCase('An administrator could not confirm that you were $name')} '
            'If you were, have a word with them and ask again.',
      ),
      api.ClaimRequestState.gone => (
        'No longer open',
        '$name was claimed or removed in the meantime.',
      ),
    };
    return _row(
      title: title,
      detail: detail,
      button: isWaiting ? 'Take back' : 'OK',
      label: isWaiting ? 'Take the request back' : 'Put the answer away',
      onPressed: _close,
    );
  }

  Widget _row({
    required String title,
    required String detail,
    required String button,
    required String label,
    required VoidCallback onPressed,
  }) => SettingsDetailRow(
    icon: AppIcons.restoreAccess,
    title: title,
    detail: detail,
    trailing: AppButton(
      label: button,
      semanticLabel: label,
      size: AppButtonSize.sm,
      busy: _busy,
      onPressed: onPressed,
    ),
    stackTrailingWhenNarrow: true,
    stackBelowWidth: 300,
    error: actionError,
    onErrorDismiss: clearActionError,
  );
}
