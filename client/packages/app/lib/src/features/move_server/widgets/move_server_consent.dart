// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The wait for the owner on Discord, who agrees by typing a code there.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../providers/toasts.dart';
import '../../../widgets/run_guarded.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_info_line.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../../settings/widgets/settings_value_row.dart';
import '../providers/move_server.dart';
import '../providers/move_server_words.dart';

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

  void _copy(String command) {
    unawaited(Clipboard.setData(ClipboardData(text: command)));
    ref
        .read(toastsProvider.notifier)
        .show('Command copied.', severity: AppToastSeverity.success);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final import = widget.import;
    final code = import.code;
    final left = import.codeSecondsLeft ?? 0;
    final works = code != null && left > 0;
    return SettingsSectionCard(
      title: 'The owner has to agree',
      description: 'The owner of the Discord server types this command there.',
      children: [
        SettingsCardBlock(
          gap: AppSpacing.s12,
          children: [
            if (works) ...[
              SelectableText(
                '/move $code',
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
                    label: 'Copy',
                    semanticLabel: 'Copy command',
                    icon: AppIcons.copy,
                    variant: AppButtonVariant.primary,
                    onPressed: () => _copy('/move $code'),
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
                AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.ghost,
                  busy: _busy == _cancelWords,
                  disabled: _busy == _newCodeWords,
                  onPressed: () => unawaited(_cancel()),
                ),
              ],
            ),
            if (actionError case final error?)
              AppErrorState(message: error, onDismiss: clearActionError),
          ],
        ),
        SettingsValueRow(label: 'Bot', value: import.botName),
        // Compared letter by letter, so it wraps and is never cut.
        SettingsDetailRow(
          title: 'Address the owner is shown',
          detail: import.space,
          monoDetail: true,
        ),
        if (!import.spaceConfirmed)
          const SettingsInfoLine(
            'Compare this address together. Whoever runs this server can '
            'settle it with SLIMM_DISCORD_REDIRECT_URI.',
            warn: true,
          ),
      ],
    );
  }
}
