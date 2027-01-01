// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Accounts from other services a member links: Discord, Slack, Steam and
/// Spotify.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../move_server/providers/claim_requests.dart';
import '../../move_server/providers/move_server.dart';
import '../../move_server/widgets/claim_code_row.dart';
import '../../move_server/widgets/claim_request_row.dart';
import '../../../providers/providers.dart';
import '../../../discord_link_callback.dart' show LinkService;
import '../providers/link_service.dart';
import '../providers/linked_accounts.dart';
import 'connection_share_rows.dart';
import 'link_outcomes.dart';
import 'linked_service_row.dart';
import 'settings_info_line.dart';
import 'settings_refresh_button.dart';
import 'spotify_connection_rows.dart';
import 'settings_section_header.dart';
import '../providers/connections_offered.dart';

class ConnectionsSection extends ConsumerWidget {
  const ConnectionsSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final links = ref.watch(myLinkedAccountsProvider);
    api.LinkedAccount? linked(String provider) =>
        links.valueOrNull?.where((l) => l.provider == provider).firstOrNull;
    final discord = linked(api.LinkedAccount.discord);
    final slack = linked(api.LinkedAccount.slack);
    final steam = linked(api.LinkedAccount.steam);
    final offered = ref.watch(connectionsOfferedProvider);
    if (!offered.any) return const LinkOutcomes(child: SizedBox.shrink());
    final openings = ref.watch(claimOpeningsProvider);
    bool isLeft(api.ImportOrigin origin) =>
        openings.left?.contains(origin) ?? true;
    final unlinked = [
      if (offered.discord &&
          discord == null &&
          isLeft(api.ImportOrigin.discord))
        LinkService.discord.label,
      if (offered.slack && slack == null && isLeft(api.ImportOrigin.slack))
        LinkService.slack.label,
    ];
    final copiedFrom = [
      for (final origin in api.ImportOrigin.values)
        if (openings.left?.contains(origin) ?? false) origin.label,
    ];
    final canUseCode = openings.left?.isNotEmpty ?? true;
    final isTrial =
        ref.watch(effectiveMeProvider.select((m) => m?.trial)) ?? false;

    final page = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (offered.accounts || offered.listening)
          SettingsSectionCard(
            title: offered.accounts ? 'Linked accounts' : 'Activity',
            description: !offered.accounts
                ? null
                : offered.slack
                ? 'Shown on your profile, except Slack.'
                : 'Shown on your profile.',
            trailing: !offered.accounts
                ? null
                : SettingsRefreshButton(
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
                    LinkedServiceRow(
                      service: LinkService.discord,
                      account: discord,
                    ),
                  if (offered.slack)
                    LinkedServiceRow(
                      service: LinkService.slack,
                      account: slack,
                    ),
                ],
              // One child per account and its switch, so no hairline parts them.
              if (offered.steam)
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LinkedServiceRow(
                      service: LinkService.steam,
                      account: steam,
                    ),
                    if (steam != null) ShareGameRow(steam: steam),
                  ],
                ),
              if (offered.spotify) ...spotifyConnectionChildren(ref),
              if (offered.listening) const ShareListeningRow(),
            ],
          ),
        if (offered.claim)
          SettingsSectionCard(
            title: 'Claim an old account',
            description: copiedFrom.isEmpty
                ? 'If this Space was copied from Discord or Slack.'
                : 'This Space was copied from ${copiedFrom.join(' and ')}.',
            children: [
              if (isTrial)
                const SettingsInfoLine(
                  'A trial account cannot claim an old one. A password makes '
                  'it a normal account that stays.',
                ),
              if (!isTrial && unlinked.isNotEmpty)
                SettingsInfoLine(
                  'Linking ${unlinked.join(' or ')} above makes your old '
                  'messages yours.',
                ),
              if (!isTrial && ref.watch(claimRequestsOfferedProvider))
                const ClaimRequestRow(),
              if (!isTrial &&
                  ref.watch(claimCodesOfferedProvider) &&
                  canUseCode)
                const ClaimCodeRow(),
            ],
          ),
      ],
    );
    return LinkOutcomes(child: page);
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
