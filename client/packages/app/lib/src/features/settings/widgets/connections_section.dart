// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Accounts from other services a member links: Discord, Steam and Spotify.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../members/widgets/linked_account_picture.dart';
import '../../move_server/providers/move_server.dart';
import '../../move_server/widgets/claim_code_sheet.dart';
import '../../../providers/app_lifecycle.dart';
import '../../../providers/providers.dart';
import '../../../widgets/run_guarded.dart';
import '../providers/discord_link_finish.dart';
import '../providers/link_finish.dart';
import '../providers/linked_accounts.dart';
import 'link_code_sheet.dart';
import 'settings_detail_row.dart';
import 'settings_info_line.dart';
import 'settings_refresh_button.dart';
import 'spotify_connection_rows.dart';
import 'steam_connection_rows.dart';
import 'settings_section_header.dart';
import '../providers/connections_offered.dart';
import '../providers/settings_actions.dart';

class ConnectionsSection extends ConsumerStatefulWidget {
  const ConnectionsSection({super.key});

  @override
  ConsumerState<ConnectionsSection> createState() => _ConnectionsSectionState();
}

class _ConnectionsSectionState extends ConsumerState<ConnectionsSection>
    with GuardedActionState<ConnectionsSection> {
  bool _busy = false;

  Future<void> _link() async {
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    await guard(
      whatFailed: 'start linking Discord',
      action: () async {
        try {
          final url = await container
              .read(settingsActionsProvider)
              .startDiscordLink();
          await openExternalHttpUrl(
            url,
            launcher: container.read(externalUrlLauncherProvider),
          );
        } on api.NotConfiguredException catch (error, stack) {
          api.AppLog.swallowed(
            api.LogTag.ui,
            'Could not start the Discord link',
            error,
            stack,
          );
          container.read(discordLinkUnavailableProvider.notifier).state = true;
        }
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _unlink() async {
    setState(() => _busy = true);
    final container = ProviderScope.containerOf(context, listen: false);
    await guard(
      whatFailed: 'unlink Discord',
      action: () async {
        await container.read(settingsActionsProvider).unlinkDiscord();
        container.invalidate(myLinkedAccountsProvider);
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(appFocusedProvider, (was, focused) {
      if (focused && was == false) ref.invalidate(myLinkedAccountsProvider);
    });
    final links = ref.watch(myLinkedAccountsProvider);
    final discord = links.valueOrNull
        ?.where((link) => link.isDiscord)
        .firstOrNull;
    final steam = links.valueOrNull?.where((link) => link.isSteam).firstOrNull;
    final offered = ref.watch(connectionsOfferedProvider);
    if (!offered.any) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (offered.accounts)
          SettingsSectionCard(
            title: 'Linked accounts',
            description: 'Shown on your profile.',
            trailing: SettingsRefreshButton(
              label: 'Refresh linked accounts',
              onPressed: () => ref.invalidate(myLinkedAccountsProvider),
            ),
            children: [
              if (offered.discord) ..._discordRows(links, discord),
              if (offered.steam) ...steamConnectionChildren(ref, steam),
              if (offered.spotify) ...spotifyConnectionChildren(ref),
            ],
          ),
        if (offered.claim)
          SettingsSectionCard(
            title: 'Old messages from elsewhere',
            description: 'If this Space was copied from Discord or Slack.',
            children: [
              if (offered.discord && discord == null)
                const SettingsInfoLine(
                  'Linking Discord above makes your old messages yours.',
                ),
              const _ClaimRow(),
            ],
          ),
      ],
    );
  }

  Widget? _discordPicture(api.LinkedAccount? discord) {
    final userId = ref.watch(sessionProvider).tokens?.userId;
    if (discord == null || userId == null) return null;
    return LinkedAccountPicture(
      userId: userId,
      account: discord,
      size: AppAvatarSize.s32,
      fallback: const SettingsBrandTile(BrandService.discord),
    );
  }

  List<Widget> _discordRows(
    AsyncValue<List<api.LinkedAccount>> links,
    api.LinkedAccount? discord,
  ) {
    if (links.hasError && discord == null) {
      return [
        Padding(
          padding: const EdgeInsets.all(AppSpacing.s16),
          child: AppErrorState(
            message: 'Could not load your connections.',
            onRetry: () => ref.invalidate(myLinkedAccountsProvider),
          ),
        ),
      ];
    }
    if (!links.hasValue) {
      return const [
        Padding(
          padding: EdgeInsets.all(AppSpacing.s16),
          child: LinearProgressIndicator(),
        ),
      ];
    }
    final status = ref.watch(discordLinkStatusProvider);
    final finishing = status is LinkFinishing;
    return [
      SettingsDetailRow(
        leading:
            _discordPicture(discord) ??
            const SettingsBrandTile(BrandService.discord),
        title: 'Discord',
        detail: finishing
            ? 'Finishing...'
            : discord == null
            ? 'Not linked'
            : discordLabel(discord),
        error: actionError,
        onErrorDismiss: clearActionError,
        trailing: AppButton(
          label: discord == null ? 'Link' : 'Unlink',
          size: AppButtonSize.sm,
          variant: discord == null
              ? AppButtonVariant.secondary
              : AppButtonVariant.danger,
          disabled: _busy || finishing,
          onPressed: () => unawaited(discord == null ? _link() : _unlink()),
        ),
      ),
      if (discord == null)
        SettingsDetailRow(
          icon: AppIcons.clipboardPaste,
          title: 'Link code',
          detail: 'Paste the code from the browser page.',
          trailing: AppButton(
            label: 'Enter code',
            size: AppButtonSize.sm,
            variant: AppButtonVariant.secondary,
            disabled: finishing,
            onPressed: () => unawaited(showDiscordLinkCodeSheet(context)),
          ),
        ),
      if (discord == null && !ref.watch(claimCodesOfferedProvider))
        const SettingsInfoLine(
          'Was this Space copied from Discord? Linking brings your old '
          'messages.',
        ),
      if (status is LinkFailed)
        SettingsCardBlock(
          children: [
            AppErrorState(
              message: status.message,
              onDismiss: () => ref
                  .read(discordLinkStatusProvider.notifier)
                  .set(const LinkIdle()),
            ),
          ],
        ),
    ];
  }
}

/// For whoever cannot link the Discord account their old messages belong to.
class _ClaimRow extends StatelessWidget {
  const _ClaimRow();

  @override
  Widget build(BuildContext context) => SettingsDetailRow(
    icon: AppIcons.resetCode,
    title: 'Claim an old account',
    detail: 'With a code from an administrator of this Space.',
    trailing: AppButton(
      label: 'Enter code',
      semanticLabel: 'Enter a claim code',
      size: AppButtonSize.sm,
      onPressed: () => unawaited(showClaimAccountSheet(context)),
    ),
    stackTrailingWhenNarrow: true,
    stackBelowWidth: 300,
  );
}

/// The display name beside the username when there is one.
String discordLabel(api.LinkedAccount link) => link.displayName == null
    ? link.username
    : '${link.displayName} (${link.username})';
