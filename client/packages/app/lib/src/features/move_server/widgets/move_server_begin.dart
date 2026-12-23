// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first step: what a copy brings and leaves, how to make the bot that
/// reads the server, and the field for its token.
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
import '../../settings/widgets/settings_disclosure.dart';
import '../../settings/widgets/settings_field.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_server.dart';

const _developerPortal = 'https://discord.com/developers/applications';

/// What comes over and what cannot.
class MoveServerContents extends StatelessWidget {
  const MoveServerContents({super.key});

  @override
  Widget build(BuildContext context) => const SettingsSectionCard(
    title: 'What is copied',
    description: 'Your server on Discord stays as it is.',
    children: [
      SettingsDetailRow(
        icon: AppIcons.hash,
        title: 'Channels and messages',
        detail: 'With files, threads, polls, pins and reaction counts.',
      ),
      SettingsDetailRow(
        icon: AppIcons.shield,
        title: 'Roles and rights',
        detail: 'Rights over other people wait until you give them.',
      ),
      SettingsDetailRow(
        icon: AppIcons.members,
        title: 'People',
        detail: 'Names and pictures, marked until each person joins.',
      ),
      SettingsDetailRow(
        icon: AppIcons.smile,
        title: 'Emoji, server name and picture',
      ),
      SettingsDisclosure(
        title: 'What cannot be copied',
        summary: '5 things',
        children: [
          SettingsDetailRow(
            title: 'Sign-ins',
            detail:
                'Everybody makes an account here and claims their messages.',
          ),
          SettingsDetailRow(
            title: 'Private messages',
            detail: 'No bot can read them.',
          ),
          SettingsDetailRow(
            title: 'Channels your bot cannot see',
            detail: 'The report names each one.',
          ),
          SettingsDetailRow(
            title: 'Who reacted and who voted',
            detail: 'Only the numbers come over.',
          ),
          SettingsDetailRow(
            title: 'Deleted messages and earlier versions',
            detail: 'Discord does not hand them out.',
          ),
        ],
      ),
    ],
  );
}

/// The steps to a bot of one's own, and its token. [again] when an earlier
/// copy is here already.
class MoveServerBegin extends ConsumerStatefulWidget {
  const MoveServerBegin({super.key, this.again = false});

  final bool again;

  @override
  ConsumerState<MoveServerBegin> createState() => _MoveServerBeginState();
}

class _MoveServerBeginState extends ConsumerState<MoveServerBegin> {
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
      await ref.read(moveServerActionsProvider).begin(token);
    } on api.ApiException catch (error, stack) {
      final said = reportFailureSentence(
        api.LogTag.ui,
        'check your bot',
        error,
        stack,
      );
      // The server's own sentence says what to change at the bot.
      if (error is api.ConflictException || error is api.BadRequestException) {
        refused = sentenceCase(error.message);
      } else {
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
  Widget build(BuildContext context) => SettingsSectionCard(
    title: widget.again ? 'Copy again' : 'Your Discord bot',
    description: widget.again
        ? 'Brings what is new and fills what is missing.'
        : 'A bot of your own reads the server for the copy.',
    children: [
      _step(
        1,
        'Create a bot',
        'In the developer portal of Discord.',
        trailing: AppButton(
          label: 'Open portal',
          icon: AppIcons.externalLink,
          size: AppButtonSize.sm,
          onPressed: () => unawaited(
            openExternalHttpUrl(
              _developerPortal,
              launcher: ref.read(externalUrlLauncherProvider),
            ),
          ),
        ),
      ),
      _step(
        2,
        'Turn on two intents',
        'Message Content, and Server Members for people who never wrote.',
      ),
      _step(
        3,
        'Invite it as administrator',
        'It copies only the channels it can see.',
      ),
      SettingsCardBlock(
        gap: AppSpacing.s12,
        children: [
          SettingsField(
            label: 'Bot token',
            helper: _refused == null
                ? 'Deleted from the server when the copy ends.'
                : null,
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
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: AppButton(
              label: 'Check the bot',
              variant: AppButtonVariant.primary,
              busy: _busy,
              disabled: _token.text.trim().isEmpty,
              onPressed: () => unawaited(_submit()),
            ),
          ),
        ],
      ),
    ],
  );

  Widget _step(int number, String title, String detail, {Widget? trailing}) =>
      SettingsDetailRow(
        leading: _StepNumber(number),
        title: title,
        detail: detail,
        trailing: trailing,
        stackTrailingWhenNarrow: true,
        stackBelowWidth: 340,
      );
}

class _StepNumber extends StatelessWidget {
  const _StepNumber(this.number);

  final int number;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return Container(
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
    );
  }
}
