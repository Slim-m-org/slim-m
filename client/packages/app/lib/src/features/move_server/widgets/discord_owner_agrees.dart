// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What is to do on Discord before its server's owner has agreed: the bot, and
/// the code only the owner can use. For the copy and for keeping up with it.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../../format.dart' show roughTime;
import '../../../providers/toasts.dart';
import '../../../widgets/copy_with_notice.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server_words.dart';
import 'move_server_token.dart';

const _newCodeWords = 'make a new code';
const _cancelWords = 'cancel it';

class DiscordOwnerAgrees extends ConsumerStatefulWidget {
  const DiscordOwnerAgrees({
    super.key,
    required this.description,
    required this.botName,
    required this.botDoes,
    required this.inviteUrl,
    required this.code,
    required this.codeSecondsLeft,
    required this.space,
    required this.isSpaceConfirmed,
    required this.agreeButton,
    required this.onNewCode,
    required this.onCancel,
  });

  final String description;
  final String botName;
  final String botDoes;
  final String? inviteUrl;
  final String? code;
  final int codeSecondsLeft;

  /// The address the owner is shown, and whether this server set it itself.
  final String space;
  final bool isSpaceConfirmed;

  /// What the bot's button at Discord says.
  final String agreeButton;
  final Future<void> Function() onNewCode;
  final Future<void> Function() onCancel;

  @override
  ConsumerState<DiscordOwnerAgrees> createState() => _DiscordOwnerAgreesState();
}

class _DiscordOwnerAgreesState extends ConsumerState<DiscordOwnerAgrees>
    with GuardedActionState<DiscordOwnerAgrees> {
  /// The action that is on its way.
  String? _busy;

  Future<void> _run(String what, Future<void> Function() action) async {
    if (_busy != null) return;
    setState(() => _busy = what);
    await guard(whatFailed: what, action: action);
    if (mounted) setState(() => _busy = null);
  }

  /// The code alone: a slash command pasted as text is only a message there.
  void _copy(String code) {
    unawaited(
      copyWithNotice(ref.read(toastsProvider.notifier), code, 'Code copied.'),
    );
  }

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: 'Two things on Discord',
    description: widget.description,
    children: [
      MoveServerStep(
        1,
        title: 'Add ${widget.botName} to your server',
        detail:
            'Keep Administrator selected so it can see every channel. '
            '${widget.botDoes} Already there? Continue with 2.',
        action: switch (widget.inviteUrl) {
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
      _code(context),
      // Compared letter by letter, so it wraps and is never cut.
      SettingsDetailRow(
        title: 'Address the owner is shown',
        detail: widget.space,
        monoDetail: true,
      ),
      SettingsInfoLine(
        'The bot answers with this address. The owner compares it and '
        'presses "${widget.agreeButton}". This page then continues '
        'automatically.',
      ),
      if (!widget.isSpaceConfirmed)
        const SettingsInfoLine(
          'It is the address you opened slim-m with. If Discord shows the '
          'owner another one, stop.',
        ),
    ],
  );

  Widget _code(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final code = widget.codeSecondsLeft > 0 ? widget.code : null;
    return SettingsCardBlock(
      gap: AppSpacing.s12,
      children: [
        if (code != null) ...[
          SelectableText(
            code,
            style: AppText.title.copyWith(
              fontFamily: AppFonts.mono,
              color: tokens.textPrimary,
            ),
          ),
          Text(
            'Works once, for ${roughTime(widget.codeSecondsLeft)}. '
            'Only the owner can use it, not an administrator.',
            style: AppText.caption.copyWith(color: tokens.textSecondary),
          ),
        ] else
          Text(
            'The code has expired.',
            style: AppText.ui.copyWith(color: tokens.textPrimary),
          ),
        Wrap(
          spacing: AppSpacing.s8,
          runSpacing: AppSpacing.s8,
          children: [
            if (code != null)
              AppButton(
                label: 'Copy code',
                icon: AppIcons.copy,
                variant: AppButtonVariant.primary,
                onPressed: () => _copy(code),
              ),
            AppButton(
              label: 'New code',
              variant: code != null
                  ? AppButtonVariant.secondary
                  : AppButtonVariant.primary,
              busy: _busy == _newCodeWords,
              disabled: _busy == _cancelWords,
              onPressed: () => unawaited(_run(_newCodeWords, widget.onNewCode)),
            ),
            AppButton(
              label: 'Cancel',
              variant: AppButtonVariant.ghost,
              busy: _busy == _cancelWords,
              disabled: _busy == _newCodeWords,
              onPressed: () => unawaited(_run(_cancelWords, widget.onCancel)),
            ),
          ],
        ),
        if (actionError case final error?)
          AppErrorState(message: error, onDismiss: clearActionError),
      ],
    );
  }
}
