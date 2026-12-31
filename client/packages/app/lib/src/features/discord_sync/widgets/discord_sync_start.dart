// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Beginning to keep up with Discord: what the owner of the server there will
/// see and agree to, the bot, and the wait for their yes.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../../widgets/run_guarded.dart';
import '../../move_server/widgets/discord_owner_agrees.dart';
import '../../move_server/widgets/host_ask_link.dart' show HostAskLink;
import '../../move_server/widgets/move_server_token.dart';
import '../../settings/providers/linked_accounts.dart'
    show externalUrlLauncherProvider;
import '../../settings/widgets/settings_section_header.dart';
import '../providers/discord_sync.dart';

/// The button the bot answers with: `slimm-discord-reader/src/command.rs`.
const _agreeButton = 'Start sync';

/// In the order of `docs/discord-compat/design.md`, "The question before switching it on".
const _agreedTo = [
  'New messages there also appear in this Space.',
  'Administrators here can read them.',
  "Replies from here appear there, with the writer's name.",
  'After an outage, messages from a briefly private channel can appear here.',
  'Either side can stop it. Every message stays.',
];

Future<void> showDiscordSyncStart(
  BuildContext context, {
  required bool isHosted,
}) => showAppSheet<void>(
  context,
  builder: (_) => _StartSheet(isHosted: isHosted),
);

class _StartSheet extends ConsumerStatefulWidget {
  const _StartSheet({required this.isHosted});

  final bool isHosted;

  @override
  ConsumerState<_StartSheet> createState() => _StartSheetState();
}

class _StartSheetState extends ConsumerState<_StartSheet>
    with GuardedActionState<_StartSheet> {
  bool _busy = false;

  Future<void> _begin([String? token]) async {
    final navigator = Navigator.of(context);
    await ref.read(discordSyncActionsProvider).begin(token);
    if (mounted) navigator.pop();
  }

  Future<void> _makeLink() async {
    setState(() => _busy = true);
    await guard(whatFailed: 'make the link', action: _begin);
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const AppSheetHeader(
            'Start Discord sync?',
            caption: 'The Discord server owner must approve this.',
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.s16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: AppSpacing.s8,
              children: [
                for (final words in _agreedTo)
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: AppSpacing.s8,
                    children: [
                      Icon(
                        AppIcons.check,
                        size: AppSizes.icon16,
                        color: tokens.textSecondary,
                      ),
                      Expanded(
                        child: Text(
                          words,
                          style: AppText.ui.copyWith(color: tokens.textPrimary),
                        ),
                      ),
                    ],
                  ),
              ],
            ),
          ),
          if (widget.isHosted)
            _hosted()
          else
            AppCardRowScope(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _ownBot(),
              ),
            ),
        ],
      ),
    );
  }

  Widget _hosted() => SettingsCardBlock(
    gap: AppSpacing.s12,
    children: [
      if (actionError case final error?)
        AppErrorState(message: error, onDismiss: clearActionError),
      AppButton(
        label: 'Create approval link',
        variant: AppButtonVariant.primary,
        full: true,
        busy: _busy,
        onPressed: () => unawaited(_makeLink()),
      ),
    ],
  );

  List<Widget> _ownBot() => [
    const SizedBox(height: AppSpacing.s8),
    const MoveServerStep(
      1,
      title: 'Open your bot on Discord',
      detail: 'Choose Bot in the menu, then Reset Token, then Copy.',
      action: OpenDiscordBotsButton(),
    ),
    const MoveServerStep(
      2,
      title: 'Paste it here',
      detail: 'Next, you get a code for the owner.',
    ),
    MoveServerTokenForm(
      submitLabel: 'Continue',
      helper: 'Like a password for the bot. Deleted when you stop.',
      onSubmit: (_, token) => _begin(token),
    ),
  ];
}

/// The wait for the owner of the Discord server: a code to type there for a
/// bot of one's own, a page to open where the host brings it.
class DiscordSyncAgreement extends ConsumerWidget {
  const DiscordSyncAgreement(this.link, {super.key, required this.isHosted});

  final api.DiscordLink link;
  final bool isHosted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final actions = ref.read(discordSyncActionsProvider);
    if (isHosted) return _AskLink(link.ask);
    return DiscordOwnerAgrees(
      description: 'Nothing syncs until the owner approves.',
      botName: link.botName,
      botDoes: 'It only posts replies.',
      inviteUrl: link.inviteUrl,
      code: link.code,
      codeSecondsLeft: link.codeSecondsLeft ?? 0,
      space: link.space,
      isSpaceConfirmed: link.isSpaceConfirmed,
      agreeButton: _agreeButton,
      onNewCode: actions.askAgain,
      onCancel: actions.stop,
    );
  }
}

class _AskLink extends ConsumerStatefulWidget {
  const _AskLink(this.ask);

  /// Null once it ran out or was turned down.
  final api.DiscordLinkAsk? ask;

  @override
  ConsumerState<_AskLink> createState() => _AskLinkState();
}

class _AskLinkState extends ConsumerState<_AskLink>
    with GuardedActionState<_AskLink> {
  static const _makeLink = 'make the link';
  static const _cancel = 'cancel it';

  /// The action that is on its way.
  String? _busy;

  Future<void> _run(String what, Future<void> Function() action) async {
    if (_busy != null) return;
    setState(() => _busy = what);
    await guard(whatFailed: what, action: action);
    if (mounted) setState(() => _busy = null);
  }

  @override
  Widget build(BuildContext context) {
    final actions = ref.read(discordSyncActionsProvider);
    final now = DateTime.now().millisecondsSinceEpoch;
    final ask = switch (widget.ask) {
      final ask? when ask.until > now => ask,
      _ => null,
    };
    return HostAskLink(
      ask?.url,
      until: ask?.until ?? 0,
      title: 'Approval link',
      description: 'Open it yourself, or send it to the owner.',
      below: [
        if (ask != null)
          AppButton(
            label: 'Open link',
            icon: AppIcons.externalLink,
            full: true,
            onPressed: () => unawaited(
              openExternalHttpUrl(
                ask.url,
                launcher: ref.read(externalUrlLauncherProvider),
              ),
            ),
          )
        else
          AppButton(
            label: 'New link',
            variant: AppButtonVariant.primary,
            full: true,
            busy: _busy == _makeLink,
            onPressed: () => unawaited(_run(_makeLink, actions.askAgain)),
          ),
        AppButton(
          label: 'Cancel',
          variant: AppButtonVariant.ghost,
          full: true,
          busy: _busy == _cancel,
          onPressed: () => unawaited(_run(_cancel, actions.stop)),
        ),
        if (actionError case final error?)
          AppErrorState(message: error, onDismiss: clearActionError),
      ],
    );
  }
}
