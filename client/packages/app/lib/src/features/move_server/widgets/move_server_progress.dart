// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// A copy that goes on or stands still, with the ways to halt, continue and
/// end it.
library;

import 'dart:async';
import 'dart:math' as math;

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
import '../providers/move_server.dart';
import '../providers/move_server_steps.dart';
import '../providers/move_server_words.dart' show OriginWords;
import 'move_server_step_list.dart';

class MoveServerProgress extends ConsumerStatefulWidget {
  const MoveServerProgress(this.import, {super.key});

  final api.DiscordImport import;

  @override
  ConsumerState<MoveServerProgress> createState() => _MoveServerProgressState();
}

class _MoveServerProgressState extends ConsumerState<MoveServerProgress>
    with GuardedActionState<MoveServerProgress> {
  bool _busy = false;

  /// The highest seen: going on after a pause repeats the first steps quickly.
  late double _whole;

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
          'What is here already stays, and you can remove it afterwards. A new '
          'copy goes on from there; '
          '${widget.import.origin == api.ImportOrigin.slack ? 'you choose the export again' : 'the owner on Discord agrees again'}.',
      confirmLabel: 'Stop copying',
      cancelLabel: 'Keep going',
    );
    if (confirmed && mounted) await _run('stop the copy', actions.cancel);
  }

  @override
  void initState() {
    super.initState();
    _whole = wholeShare(widget.import);
  }

  @override
  void didUpdateWidget(MoveServerProgress old) {
    super.didUpdateWidget(old);
    final now = wholeShare(widget.import);
    final isSame = old.import.id == widget.import.id;
    _whole = isSame ? math.max(_whole, now) : now;
  }

  @override
  Widget build(BuildContext context) {
    final import = widget.import;
    final paused = import.state == api.DiscordImportState.paused;
    final wantsToken = wantsAnotherToken(import);
    final now = stepOf(import);
    final steps = stepsOf(import);
    final time = timeLeftWords(import);
    return SettingsSectionCard(
      title: paused
          ? '${import.guildName ?? 'The copy'} is paused'
          : 'Copying ${import.guildName ?? 'your server'}',
      children: [
        if (pauseWords(import) case final words? when paused && !wantsToken)
          SettingsCardBlock(
            children: [
              AppErrorState(message: import.origin.told(sentenceCase(words))),
            ],
          ),
        SettingsMeterRow(
          label:
              'Step ${steps.indexOf(now) + 1} of ${steps.length}: ${now.title}',
          value: '${(_whole * 100).round()}%',
          of: paused || time == null ? null : '- $time',
          fraction: _whole,
        ),
        if (waitWords(import.progress) case final words? when !paused)
          Semantics(
            liveRegion: true,
            child: SettingsInfoLine(import.origin.told(words), warn: true),
          ),
        MoveServerSteps(import),
        SettingsCardBlock(
          gap: AppSpacing.s12,
          children: [
            _buttons(paused, canContinue: !wantsToken),
            if (actionError case final error?)
              AppErrorState(message: error, onDismiss: clearActionError),
          ],
        ),
        SettingsInfoLine(
          paused
              ? wantsToken
                    ? 'It goes on once the bot has its new token.'
                    : 'Continue goes on from the same place.'
              : canCloseWords,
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
