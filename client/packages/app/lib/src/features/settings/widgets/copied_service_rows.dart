// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The Connections rows of a service a Space can be copied from: Discord or
/// Slack. Linking it brings the old messages along.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../../widgets/run_guarded.dart';
import '../../move_server/providers/move_server.dart';
import '../providers/discord_link_finish.dart';
import '../providers/link_finish.dart';
import '../providers/linked_accounts.dart';
import '../providers/settings_actions.dart';
import '../providers/slack_link_finish.dart';
import 'link_code_sheet.dart';
import 'settings_detail_row.dart';
import 'settings_hairline.dart';
import 'settings_info_line.dart';
import 'settings_section_header.dart';

/// What differs between the two.
enum CopiedService {
  discord('Discord', codeTitle: 'Link code'),
  slack('Slack', codeTitle: 'Slack link code');

  const CopiedService(this.label, {required this.codeTitle});

  final String label;
  final String codeTitle;

  NotifierProvider<LinkStatusController, LinkStatus> get status =>
      switch (this) {
        discord => discordLinkStatusProvider,
        slack => slackLinkStatusProvider,
      };

  StateProvider<bool> get unavailable => switch (this) {
    discord => discordLinkUnavailableProvider,
    slack => slackLinkUnavailableProvider,
  };

  Future<String> start(SettingsActions actions) => switch (this) {
    discord => actions.startDiscordLink(),
    slack => actions.startSlackLink(),
  };

  Future<void> unlink(SettingsActions actions) => switch (this) {
    discord => actions.unlinkDiscord(),
    slack => actions.unlinkSlack(),
  };

  Future<void> askForCode(BuildContext context) => switch (this) {
    discord => showDiscordLinkCodeSheet(context),
    slack => showSlackLinkCodeSheet(context),
  };

  String nameOf(api.LinkedAccount account) => switch (this) {
    discord => discordLabel(account),
    slack => '${account.username}, seen only by you',
  };
}

class CopiedServiceRows extends ConsumerStatefulWidget {
  const CopiedServiceRows({
    super.key,
    required this.service,
    required this.account,
    required this.leading,
  });

  final CopiedService service;

  /// What the member linked; null when nothing is.
  final api.LinkedAccount? account;
  final Widget leading;

  @override
  ConsumerState<CopiedServiceRows> createState() => _CopiedServiceRowsState();
}

class _CopiedServiceRowsState extends ConsumerState<CopiedServiceRows>
    with GuardedActionState<CopiedServiceRows> {
  bool _busy = false;

  CopiedService get _service => widget.service;

  Future<void> _link() async {
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    await guard(
      whatFailed: 'start linking ${_service.label}',
      action: () async {
        try {
          final url = await _service.start(
            container.read(settingsActionsProvider),
          );
          await openExternalHttpUrl(
            url,
            launcher: container.read(externalUrlLauncherProvider),
          );
        } on api.NotConfiguredException catch (error, stack) {
          api.AppLog.swallowed(
            api.LogTag.ui,
            'Could not start the ${_service.label} link',
            error,
            stack,
          );
          container.read(_service.unavailable.notifier).state = true;
        }
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _unlink() async {
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    await guard(
      whatFailed: 'unlink ${_service.label}',
      action: () async {
        await _service.unlink(container.read(settingsActionsProvider));
        container.invalidate(myLinkedAccountsProvider);
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final account = widget.account;
    final status = ref.watch(_service.status);
    final finishing = status is LinkFinishing;
    return SettingsRowGroup(
      children: [
        SettingsDetailRow(
          leading: widget.leading,
          title: _service.label,
          detail: finishing
              ? 'Finishing...'
              : account == null
              ? 'Not linked'
              : _service.nameOf(account),
          error: actionError,
          onErrorDismiss: clearActionError,
          trailing: AppButton(
            label: account == null ? 'Link' : 'Unlink',
            semanticLabel:
                '${account == null ? 'Link' : 'Unlink'} ${_service.label}',
            size: AppButtonSize.sm,
            variant: account == null
                ? AppButtonVariant.secondary
                : AppButtonVariant.danger,
            disabled: _busy || finishing,
            onPressed: () => unawaited(account == null ? _link() : _unlink()),
          ),
        ),
        if (account == null)
          SettingsDetailRow(
            icon: AppIcons.clipboardPaste,
            title: _service.codeTitle,
            detail: 'Paste the code from the browser page.',
            trailing: AppButton(
              label: 'Enter code',
              semanticLabel: 'Enter the ${_service.label} link code',
              size: AppButtonSize.sm,
              variant: AppButtonVariant.secondary,
              disabled: finishing,
              onPressed: () => unawaited(_service.askForCode(context)),
            ),
          ),
        if (account == null && !ref.watch(claimCodesOfferedProvider))
          SettingsInfoLine(
            'Was this Space copied from ${_service.label}? Linking brings '
            'your old messages.',
          ),
        if (status is LinkFailed)
          SettingsCardBlock(
            children: [
              AppErrorState(
                message: status.message,
                onDismiss: () =>
                    ref.read(_service.status.notifier).set(const LinkIdle()),
              ),
            ],
          ),
      ],
    );
  }
}

/// The display name beside the username when there is one.
String discordLabel(api.LinkedAccount link) => link.displayName == null
    ? link.username
    : '${link.displayName} (${link.username})';
