// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A copy that goes on or stands still, with the ways to halt, continue and
/// end it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../format.dart';
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_meter_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_value_row.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';

class MoveServerProgress extends ConsumerStatefulWidget {
  const MoveServerProgress(this.import, {super.key});

  final api.DiscordImport import;

  @override
  ConsumerState<MoveServerProgress> createState() => _MoveServerProgressState();
}

class _MoveServerProgressState extends ConsumerState<MoveServerProgress>
    with GuardedActionState<MoveServerProgress> {
  bool _busy = false;

  Future<void> _run(String whatFailed, Future<void> Function() action) async {
    setState(() => _busy = true);
    await guard(whatFailed: whatFailed, action: action);
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _stop() async {
    final actions = ref.read(moveServerActionsProvider);
    final confirmed = await confirmDangerousAction(
      context,
      title: 'Stop this copy?',
      message:
          'What is here already stays. A new copy goes on from there, and '
          'the owner on Discord has to agree again.',
      confirmLabel: 'Stop copying',
      cancelLabel: 'Keep going',
    );
    if (confirmed && mounted) await _run('stop the copy', actions.cancel);
  }

  @override
  Widget build(BuildContext context) {
    final import = widget.import;
    final paused = import.state == api.DiscordImportState.paused;
    final progress = import.progress;
    final left = progress.secondsLeft;
    return SettingsSectionCard(
      title: paused
          ? '${import.guildName ?? 'The copy'} is paused'
          : 'Copying ${import.guildName ?? 'your server'}',
      children: [
        if (paused && import.problem != null)
          SettingsCardBlock(
            children: [AppErrorState(message: sentenceCase(import.problem!))],
          ),
        if (progress.messagesToCheck > 0)
          SettingsMeterRow(
            label: 'Messages compared',
            value: formatCount(progress.messagesChecked),
            of: 'of ${formatCount(progress.messagesToCheck)}',
            fraction: comparedShare(progress),
          )
        else
          SettingsMeterRow(
            label: 'Messages',
            value: formatCount(progress.messages),
            of: progress.messagesExpected > 0
                ? 'of ${formatCount(progress.messagesExpected)}'
                : null,
            fraction: copiedShare(progress),
          ),
        SettingsValueRow(
          label: 'Channels and threads',
          value:
              '${formatCount(progress.channelsDone)} of '
              '${formatCount(progress.channels)}',
        ),
        if (progress.filesWaiting > 0)
          SettingsValueRow(
            label: 'Files on their way',
            value: formatCount(progress.filesWaiting),
          ),
        if (progress.filesFailed > 0)
          SettingsValueRow(
            label: 'Files that failed',
            value: formatCount(progress.filesFailed),
          ),
        if (!paused && left != null)
          SettingsValueRow(label: 'Time left', value: roughTime(left)),
        SettingsInfoLine(
          paused
              ? 'Continue goes on from the same place.'
              : '${workWords(import)} Everybody can use the Space '
                    'meanwhile.',
        ),
        SettingsCardBlock(
          gap: AppSpacing.s12,
          children: [
            _buttons(paused),
            if (actionError case final error?)
              AppErrorState(message: error, onDismiss: clearActionError),
          ],
        ),
      ],
    );
  }

  Widget _buttons(bool paused) {
    final actions = ref.read(moveServerActionsProvider);
    return Wrap(
      spacing: AppSpacing.s8,
      runSpacing: AppSpacing.s8,
      children: [
        paused
            ? AppButton(
                label: 'Continue',
                icon: AppIcons.play,
                variant: AppButtonVariant.primary,
                busy: _busy,
                onPressed: () =>
                    unawaited(_run('continue the copy', actions.resume)),
              )
            : AppButton(
                label: 'Pause',
                icon: AppIcons.pause,
                busy: _busy,
                onPressed: () =>
                    unawaited(_run('pause the copy', actions.pause)),
              ),
        AppButton(
          label: 'Stop copying...',
          variant: AppButtonVariant.danger,
          disabled: _busy,
          onPressed: () => unawaited(_stop()),
        ),
      ],
    );
  }
}
