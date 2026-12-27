// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Accounts from other services a member links: Discord, Slack, Steam and
/// Spotify.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../members/widgets/linked_account_picture.dart';
import '../../move_server/providers/claim_requests.dart';
import '../../move_server/providers/move_server.dart';
import '../../move_server/widgets/claim_code_sheet.dart';
import '../../move_server/widgets/claim_request_row.dart';
import '../../../providers/app_lifecycle.dart';
import '../../../providers/providers.dart';
import '../providers/linked_accounts.dart';
import 'copied_service_rows.dart';
import 'settings_detail_row.dart';
import 'settings_info_line.dart';
import 'settings_refresh_button.dart';
import 'spotify_connection_rows.dart';
import 'steam_connection_rows.dart';
import 'settings_section_header.dart';
import '../providers/connections_offered.dart';

class ConnectionsSection extends ConsumerWidget {
  const ConnectionsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(appFocusedProvider, (was, focused) {
      if (!focused || was != false) return;
      ref.invalidate(myLinkedAccountsProvider);
      ref.invalidate(myClaimsProvider);
    });
    final links = ref.watch(myLinkedAccountsProvider);
    api.LinkedAccount? linked(String provider) =>
        links.valueOrNull?.where((l) => l.provider == provider).firstOrNull;
    final discord = linked(api.LinkedAccount.discord);
    final slack = linked(api.LinkedAccount.slack);
    final offered = ref.watch(connectionsOfferedProvider);
    if (!offered.any) return const SizedBox.shrink();
    final openings = ref.watch(claimOpeningsProvider);
    final unlinked = [
      if (offered.discord &&
          discord == null &&
          openings.allows(api.ImportOrigin.discord))
        CopiedService.discord.label,
      if (offered.slack && slack == null) CopiedService.slack.label,
    ];
    final copiedFrom = [
      for (final origin in api.ImportOrigin.values)
        if (openings.from?.contains(origin) ?? false) origin.label,
    ];
    final canUseCode = openings.from?.isNotEmpty ?? true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (offered.accounts)
          SettingsSectionCard(
            title: 'Linked accounts',
            description: offered.slack
                ? 'Shown on your profile, except Slack.'
                : 'Shown on your profile.',
            trailing: SettingsRefreshButton(
              label: 'Refresh linked accounts',
              onPressed: () => ref.invalidate(myLinkedAccountsProvider),
            ),
            children: [
              if (offered.discord || offered.slack)
                if (links.hasError && !links.hasValue)
                  const _LinksFailed()
                else if (!links.hasValue)
                  const Padding(
                    padding: EdgeInsets.all(AppSpacing.s16),
                    child: LinearProgressIndicator(),
                  )
                else ...[
                  if (offered.discord)
                    CopiedServiceRows(
                      service: CopiedService.discord,
                      account: discord,
                      leading: _DiscordPicture(discord),
                    ),
                  if (offered.slack)
                    CopiedServiceRows(
                      service: CopiedService.slack,
                      account: slack,
                      leading: const SettingsIconTile(AppIcons.hash),
                    ),
                ],
              if (offered.steam)
                ...steamConnectionChildren(
                  ref,
                  linked(api.LinkedAccount.steam),
                ),
              if (offered.spotify) ...spotifyConnectionChildren(ref),
            ],
          ),
        if (offered.claim)
          SettingsSectionCard(
            title: 'Claim an old account',
            description: copiedFrom.isEmpty
                ? 'If this Space was copied from Discord or Slack.'
                : 'This Space was copied from ${copiedFrom.join(' and ')}.',
            children: [
              if (unlinked.isNotEmpty)
                SettingsInfoLine(
                  'Linking ${unlinked.join(' or ')} above makes your old '
                  'messages yours.',
                ),
              if (ref.watch(claimRequestsOfferedProvider))
                const ClaimRequestRow(),
              if (ref.watch(claimCodesOfferedProvider) && canUseCode)
                const _ClaimRow(),
            ],
          ),
      ],
    );
  }
}

class _LinksFailed extends ConsumerWidget {
  const _LinksFailed();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.all(AppSpacing.s16),
    child: AppErrorState(
      message: 'Could not load your connections.',
      onRetry: () => ref.invalidate(myLinkedAccountsProvider),
    ),
  );
}

class _DiscordPicture extends ConsumerWidget {
  const _DiscordPicture(this.account);

  final api.LinkedAccount? account;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    const mark = SettingsBrandTile(BrandService.discord);
    final userId = ref.watch(sessionProvider).tokens?.userId;
    final linked = account;
    if (linked == null || userId == null) return mark;
    return LinkedAccountPicture(
      userId: userId,
      account: linked,
      size: AppAvatarSize.s32,
      fallback: mark,
    );
  }
}

/// The last resort: somebody has to be there to hand out the code.
class _ClaimRow extends StatelessWidget {
  const _ClaimRow();

  @override
  Widget build(BuildContext context) => SettingsDetailRow(
    icon: AppIcons.resetCode,
    title: 'I have a code',
    detail: 'A claim code from an administrator of this Space.',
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
