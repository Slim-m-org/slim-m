// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The wait for the owner on Discord, who agrees by typing a code there.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../../providers/toasts.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';
import 'move_server_token.dart';

const _newCodeWords = 'make a new code';
const _cancelWords = 'cancel the copy';

class MoveServerConsent extends ConsumerStatefulWidget {
  const MoveServerConsent(this.import, {super.key});

  final api.DiscordImport import;

  @override
  ConsumerState<MoveServerConsent> createState() => _MoveServerConsentState();
}

class _MoveServerConsentState extends ConsumerState<MoveServerConsent>
    with GuardedActionState<MoveServerConsent> {
  /// The action that is on its way.
  String? _busy;

  Future<void> _run(String what, Future<void> Function() action) async {
    if (_busy != null) return;
    setState(() => _busy = what);
    await guard(whatFailed: what, action: action);
    if (mounted) setState(() => _busy = null);
  }

  Future<void> _newCode() =>
      _run(_newCodeWords, ref.read(moveServerActionsProvider).newCode);

  Future<void> _cancel() =>
      _run(_cancelWords, ref.read(moveServerActionsProvider).cancel);

  /// The code alone: a slash command pasted as text is only a message there.
  void _copy(String code) {
    unawaited(Clipboard.setData(ClipboardData(text: code)));
    ref
        .read(toastsProvider.notifier)
        .show('Code copied.', severity: AppToastSeverity.success);
  }

  @override
  void didUpdateWidget(MoveServerConsent old) {
    super.didUpdateWidget(old);
    if (wantsAnotherToken(old.import) != wantsAnotherToken(widget.import)) {
      clearActionError();
    }
  }

  Widget get _cancelButton => AppButton(
    label: 'Cancel',
    variant: AppButtonVariant.ghost,
    busy: _busy == _cancelWords,
    disabled: _busy == _newCodeWords,
    onPressed: () => unawaited(_cancel()),
  );

  @override
  Widget build(BuildContext context) {
    if (wantsAnotherToken(widget.import)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MoveServerNewToken(widget.import, cancel: _cancelButton),
          if (actionError case final error?)
            AppErrorState(message: error, onDismiss: clearActionError),
        ],
      );
    }
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final import = widget.import;
    final code = import.code;
    final left = import.codeSecondsLeft ?? 0;
    final works = code != null && left > 0;
    return SettingsSectionCard(
      title: 'Two things on Discord',
      description: 'Nothing is copied yet, and you choose the channels next.',
      children: [
        MoveServerStep(
          1,
          title: 'Add ${import.botName} to your server',
          detail:
              'Keep Administrator ticked, so that it sees every channel. It '
              'only reads. Already there? Go on with 2.',
          action: switch (import.inviteUrl) {
            null => null,
            final url => AppButton(
              label: 'Add the bot',
              semanticLabel: 'Add the bot to your server',
              icon: AppIcons.externalLink,
              size: AppButtonSize.sm,
              onPressed: () => unawaited(
                openExternalHttpUrl(
                  url,
                  launcher: ref.read(externalUrlLauncherProvider),
                ),
              ),
            ),
          },
        ),
        const MoveServerStep(
          2,
          title: 'The owner types $discordAgreeCommand',
          detail:
              'Choose it from the list Discord shows, then paste the code '
              'into "$discordCodeOption".',
        ),
        SettingsCardBlock(
          gap: AppSpacing.s12,
          children: [
            if (works) ...[
              SelectableText(
                code,
                style: AppText.title.copyWith(
                  fontFamily: AppFonts.mono,
                  color: tokens.textPrimary,
                ),
              ),
              Text(
                'Works once, for ${roughTime(left)}. '
                'Only the owner can use it, not an administrator.',
                style: AppText.caption.copyWith(color: tokens.textSecondary),
              ),
            ] else
              Text(
                'The code has run out.',
                style: AppText.ui.copyWith(color: tokens.textPrimary),
              ),
            Wrap(
              spacing: AppSpacing.s8,
              runSpacing: AppSpacing.s8,
              children: [
                if (works)
                  AppButton(
                    label: 'Copy code',
                    icon: AppIcons.copy,
                    variant: AppButtonVariant.primary,
                    onPressed: () => _copy(code),
                  ),
                AppButton(
                  label: 'New code',
                  variant: works
                      ? AppButtonVariant.secondary
                      : AppButtonVariant.primary,
                  busy: _busy == _newCodeWords,
                  disabled: _busy == _cancelWords,
                  onPressed: () => unawaited(_newCode()),
                ),
                _cancelButton,
              ],
            ),
            if (actionError case final error?)
              AppErrorState(message: error, onDismiss: clearActionError),
          ],
        ),
        // Compared letter by letter, so it wraps and is never cut.
        SettingsDetailRow(
          title: 'Address the owner is shown',
          detail: import.space,
          monoDetail: true,
        ),
        const SettingsInfoLine(
          'The bot answers with this address. The owner compares it and '
          'presses "$discordAgreeButton". This page then goes on by itself.',
        ),
        if (!import.spaceConfirmed)
          const SettingsInfoLine(
            'It is the address you opened slim-m with. If Discord shows the '
            'owner another one, stop.',
          ),
      ],
    );
  }
}
