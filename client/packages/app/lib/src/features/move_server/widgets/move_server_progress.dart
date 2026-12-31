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
import '../../../widgets/confirm_dialog.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_meter_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/host_move.dart';
import '../providers/move_server.dart';
import '../providers/move_server_line.dart';
import '../providers/move_server_steps.dart';
import '../providers/move_server_words.dart' show OriginWords;
import 'move_server_host.dart';
import 'move_server_step_list.dart';

class MoveServerProgress extends ConsumerStatefulWidget {
  const MoveServerProgress(
    this.import, {
    super.key,
    this.isStuck = false,
    this.host,
  });

  final api.DiscordImport import;

  /// The host waits for something else first, which a card above asks for.
  final bool isStuck;

  /// What the host's page says of it, when it goes with the host's bot.
  final api.DiscordHostMove? host;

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
          'What is here already stays, and you can remove it afterwards. A '
          'new copy continues from there; $_again.',
      confirmLabel: 'Stop copying',
      cancelLabel: 'Keep going',
    );
    if (confirmed && mounted) await _run('stop the copy', actions.cancel);
  }

  /// What a new copy asks of the owner once more.
  String get _again => switch (widget.import) {
    api.DiscordImport(origin: api.ImportOrigin.slack) =>
      'you choose the export again',
    api.DiscordImport(botOfHost: true) => 'you add the bot again',
    _ => 'the owner on Discord agrees again',
  };

  @override
  Widget build(BuildContext context) {
    final import = widget.import;
    final paused = import.state == api.DiscordImportState.paused;
    final wantsToken = wantsAnotherToken(import);
    final host = import.botOfHost ? widget.host : null;
    final repair = host?.repair;
    final whole = ref.watch(highestShareProvider).of(import, host);
    final now = stepOf(import);
    final steps = stepsOf(import);
    final time = timeLeftWords(import);
    return SettingsSectionCard(
      topGap: AppSpacing.s16,
      children: [
        if (pauseWords(import) case final words?
            when paused && !widget.isStuck && (!wantsToken || import.botOfHost))
          SettingsCardBlock(
            children: [
              AppErrorState(message: import.origin.told(sentenceCase(words))),
            ],
          ),
        SettingsMeterRow(
          label:
              'Step ${steps.indexOf(now) + 1} of ${steps.length}: ${now.title}',
          value: '${(whole * 100).round()}%',
          fraction: whole,
        ),
        if (host != null && repair != null && !widget.isStuck)
          MoveServerRepair(host)
        else if (waitWords(import.progress) case final words? when !paused)
          Semantics(
            liveRegion: true,
            child: SettingsInfoLine(import.origin.told(words), warn: true),
          ),
        MoveServerSteps(import),
        SettingsCardBlock(
          gap: AppSpacing.s12,
          children: [
            _buttons(paused, canContinue: !wantsToken && !widget.isStuck),
            if (actionError case final error?)
              AppErrorState(message: error, onDismiss: clearActionError),
          ],
        ),
        if (repair != null)
          const SettingsInfoLine('What is here stays.')
        else if (!paused) ...[
          // Below the buttons, which would jump when it comes and goes above them.
          if (time != null) SettingsInfoLine(sentenceCase(time)),
          const SettingsInfoLine(canCloseWords),
        ] else if (!wantsToken && !widget.isStuck)
          const SettingsInfoLine('Continue resumes where it stopped.')
        else if (wantsToken && !import.botOfHost)
          const SettingsInfoLine('It resumes once the bot has its new token.'),
        if (paused && host != null && repair == null)
          SettingsInfoLine(
            'The bot stays in ${host.serverName} and is offline there.',
          ),
        const SettingsInfoLine('Everybody can use the Space meanwhile.'),
      ],
    );
  }

  Widget _buttons(bool paused, {required bool canContinue}) {
    final actions = ref.read(moveServerActionsProvider);
    return Wrap(
      spacing: AppSpacing.s8,
      runSpacing: AppSpacing.s8,
      children: [
        if (paused && canContinue)
          AppButton(
            label: 'Continue',
            icon: AppIcons.play,
            variant: AppButtonVariant.primary,
            busy: _busy,
            onPressed: () =>
                unawaited(_run('continue the copy', actions.resume)),
          )
        else if (!paused)
          AppButton(
            label: 'Pause',
            icon: AppIcons.pause,
            busy: _busy,
            onPressed: () => unawaited(_run('pause the copy', actions.pause)),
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
