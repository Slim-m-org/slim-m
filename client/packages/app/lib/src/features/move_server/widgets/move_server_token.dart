// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The bot's token: the numbered steps to it, the field, and the card that
/// asks for another one when Discord refused the last.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../api_failure.dart';
import '../../../external_link.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_field.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server.dart';

const _developerPortal = 'https://discord.com/developers/applications';

/// One numbered thing to do outside of this app, with [action] to get there.
class MoveServerStep extends StatelessWidget {
  const MoveServerStep(
    this.number, {
    super.key,
    required this.title,
    required this.detail,
    this.action,
  });

  final int number;
  final String title;
  final String detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SettingsDetailRow(
      leading: Container(
        width: AppSizes.icon32,
        height: AppSizes.icon32,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: tokens.surfaceBase,
          borderRadius: BorderRadius.circular(AppRadii.control),
        ),
        child: Text(
          '$number',
          style: AppText.ui.copyWith(
            color: tokens.textSecondary,
            fontWeight: AppWeights.medium,
          ),
        ),
      ),
      title: title,
      detail: detail,
      trailing: action,
      stackTrailingWhenNarrow: true,
      stackBelowWidth: 340,
    );
  }
}

/// Opens Discord's list of bots, where every step on its side begins.
class OpenDiscordBotsButton extends ConsumerWidget {
  const OpenDiscordBotsButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) => AppButton(
    label: 'Open Discord',
    semanticLabel: "Open Discord's page for bots",
    icon: AppIcons.externalLink,
    size: AppButtonSize.sm,
    onPressed: () => unawaited(
      openExternalHttpUrl(
        _developerPortal,
        launcher: ref.read(externalUrlLauncherProvider),
      ),
    ),
  );
}

/// The field for the token, whose refusal shows under it.
class MoveServerTokenForm extends ConsumerStatefulWidget {
  const MoveServerTokenForm({
    super.key,
    required this.submitLabel,
    required this.onSubmit,
    this.helper = 'Like a password for the bot. Deleted when the copy ends.',
    this.other,
  });

  final String submitLabel;
  final Future<void> Function(MoveServerActions actions, String token) onSubmit;

  final String helper;

  /// A way out beside the button that sends the token.
  final Widget? other;

  @override
  ConsumerState<MoveServerTokenForm> createState() =>
      _MoveServerTokenFormState();
}

class _MoveServerTokenFormState extends ConsumerState<MoveServerTokenForm> {
  final _token = TextEditingController();
  bool _busy = false;
  String? _refused;
  String? _failure;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final token = _token.text.trim();
    if (_busy || token.isEmpty) return;
    setState(() {
      _busy = true;
      _refused = null;
      _failure = null;
    });
    String? refused;
    String? failure;
    try {
      await widget.onSubmit(ref.read(moveServerActionsProvider), token);
    } on api.ApiException catch (error, stack) {
      final said = reportFailureSentence(
        api.LogTag.ui,
        'check your bot',
        error,
        stack,
      );
      // The server's own sentence says what to change at the bot.
      switch (error) {
        case api.ConflictException(:final message) ||
            api.BadRequestException(:final message):
          refused = sentenceCase(message);
        default:
          failure = said;
      }
    }
    if (!mounted) return;
    if (refused == null && failure == null) _token.clear();
    setState(() {
      _busy = false;
      _refused = refused;
      _failure = failure;
    });
  }

  @override
  Widget build(BuildContext context) => SettingsCardBlock(
    gap: AppSpacing.s12,
    children: [
      SettingsField(
        label: 'Bot token',
        helper: _refused == null ? widget.helper : null,
        child: AppInput(
          key: const Key('move-server-token'),
          controller: _token,
          obscureText: true,
          mono: true,
          autocorrect: false,
          semanticLabel: 'Bot token',
          errorText: _refused,
          onChanged: (_) => setState(() => _refused = null),
          onSubmitted: (_) => unawaited(_submit()),
        ),
      ),
      if (_failure case final failure?)
        AppErrorState(
          message: failure,
          onDismiss: () => setState(() => _failure = null),
        ),
      Wrap(
        spacing: AppSpacing.s8,
        runSpacing: AppSpacing.s8,
        children: [
          AppButton(
            label: widget.submitLabel,
            variant: AppButtonVariant.primary,
            busy: _busy,
            disabled: _token.text.trim().isEmpty,
            onPressed: () => unawaited(_submit()),
          ),
          ?widget.other,
        ],
      ),
    ],
  );
}

/// Discord refused the token in the middle of a copy, which waits for another.
class MoveServerNewToken extends StatelessWidget {
  const MoveServerNewToken(this.import, {super.key, this.cancel});

  final api.DiscordImport import;

  /// The way out while the owner at Discord has not agreed and nothing below
  /// this offers one; the code they were to use is gone with the token.
  final Widget? cancel;

  @override
  Widget build(BuildContext context) => SettingsSectionCard(
    title: 'Your bot needs a new token',
    description: cancel == null
        ? 'Discord refused the old one; what is copied stays.'
        : 'Discord refused the old one.',
    children: [
      MoveServerStep(
        1,
        title: 'Open ${import.botName} at Discord',
        detail: 'Choose Bot in the menu, then Reset Token, then Copy.',
        action: const OpenDiscordBotsButton(),
      ),
      MoveServerStep(
        2,
        title: 'Paste it here',
        detail: cancel == null
            ? 'The copy continues where it stopped.'
            : 'Then you make a new code for the owner.',
      ),
      MoveServerTokenForm(
        submitLabel: 'Continue',
        other: cancel,
        onSubmit: (actions, token) => actions.replaceToken(token),
      ),
    ],
  );
}
