// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Copied channels Discord has nothing of any more: whether the copy goes too
/// is asked once for each.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../format.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';

/// The largest come first; answering them brings the next into view.
const _maxShown = 20;

class MoveServerGone extends StatelessWidget {
  const MoveServerGone(this.gone, {super.key});

  final List<api.DiscordImportGone> gone;

  @override
  Widget build(BuildContext context) {
    final more = gone.length - _maxShown;
    return SettingsSectionCard(
      title: 'Gone on Discord',
      description: 'Decide whether the copy goes too.',
      children: [
        for (final one in gone.take(_maxShown))
          _GoneRow(one, key: ValueKey(one.channelId)),
        if (more > 0) SettingsInfoLine('And ${formatCount(more)} more.'),
      ],
    );
  }
}

class _GoneRow extends ConsumerStatefulWidget {
  const _GoneRow(this.gone, {super.key});

  final api.DiscordImportGone gone;

  @override
  ConsumerState<_GoneRow> createState() => _GoneRowState();
}

class _GoneRowState extends ConsumerState<_GoneRow>
    with GuardedActionState<_GoneRow> {
  /// The answer on its way: true to delete.
  bool? _answer;

  api.DiscordImportGone get _gone => widget.gone;

  Future<void> _send({required bool delete}) async {
    setState(() => _answer = delete);
    await guard(
      whatFailed: delete ? 'delete the copy' : 'keep the copy',
      action: () => ref
          .read(moveServerActionsProvider)
          .answerGone(_gone.channelId, delete: delete),
    );
    if (mounted) setState(() => _answer = null);
  }

  Future<void> _delete() async {
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Delete the copy of ${_gone.name}?',
      message:
          'This deletes ${countOf(_gone.messages, 'copied message', 'copied messages')} '
          'for everyone and cannot be undone. What members wrote here stays, '
          'and the channel with it.',
      confirmLabel: 'Delete for good',
    );
    if (confirmed && mounted) await _send(delete: true);
  }

  @override
  Widget build(BuildContext context) {
    final count = countOf(_gone.messages, 'message', 'messages');
    return SettingsDetailRow(
      icon: AppIcons.hash,
      title: _gone.name,
      detail: _gone.isDeleting
          ? 'Being deleted here.'
          : _gone.isDeleted
          ? 'Deleted on Discord, $count here.'
          : 'Empty on Discord, $count here.',
      error: actionError,
      onErrorDismiss: clearActionError,
      stackTrailingWhenNarrow: !_gone.isDeleting,
      trailing: _gone.isDeleting
          ? const AppSpinner(size: AppSpinnerSize.sm)
          : Wrap(
              spacing: AppSpacing.s8,
              children: [
                AppButton(
                  label: 'Keep',
                  semanticLabel: 'Keep the copy of ${_gone.name}',
                  size: AppButtonSize.sm,
                  busy: _answer == false,
                  disabled: _answer ?? false,
                  onPressed: () => unawaited(_send(delete: false)),
                ),
                AppButton(
                  label: 'Delete...',
                  semanticLabel: 'Delete the copy of ${_gone.name}',
                  variant: AppButtonVariant.danger,
                  size: AppButtonSize.sm,
                  busy: _answer ?? false,
                  disabled: _answer == false,
                  onPressed: () => unawaited(_delete()),
                ),
              ],
            ),
    );
  }
}
