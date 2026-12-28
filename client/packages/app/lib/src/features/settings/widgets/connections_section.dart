// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Accounts from other services a member links: Discord, Slack, Steam and
/// Spotify.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../move_server/providers/claim_requests.dart';
import '../../move_server/providers/move_server.dart';
import '../../move_server/widgets/claim_code_sheet.dart';
import '../../move_server/widgets/claim_request_row.dart';
import '../../../providers/app_lifecycle.dart';
import '../../../providers/providers.dart';
import '../../../discord_link_callback.dart' show LinkService;
import '../providers/link_finish.dart';
import '../providers/link_service.dart';
import '../providers/linked_accounts.dart';
import 'link_modal.dart';
import 'linked_service_row.dart';
import 'settings_detail_row.dart';
import 'settings_info_line.dart';
import 'settings_refresh_button.dart';
import 'spotify_connection_rows.dart';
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
    if (!offered.any) return const _LinkOutcomes(child: SizedBox.shrink());
    final openings = ref.watch(claimOpeningsProvider);
    final unlinked = [
      if (offered.discord &&
          discord == null &&
          openings.allows(api.ImportOrigin.discord))
        LinkService.discord.label,
      if (offered.slack && slack == null) LinkService.slack.label,
    ];
    final copiedFrom = [
      for (final origin in api.ImportOrigin.values)
        if (openings.from?.contains(origin) ?? false) origin.label,
    ];
    final canUseCode = openings.from?.isNotEmpty ?? true;
    final isTrial =
        ref.watch(effectiveMeProvider.select((m) => m?.trial)) ?? false;

    final page = Column(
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
              if (offered.steam)
                LinkedServiceRow(
                  service: LinkService.steam,
                  account: linked(api.LinkedAccount.steam),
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
                const _ClaimRow(),
            ],
          ),
      ],
    );
    return _LinkOutcomes(child: page);
  }
}

/// Shows the outcome of a link that came back while no dialog was up, such as
/// from a `slimm://` link or a web redirect.
class _LinkOutcomes extends ConsumerStatefulWidget {
  const _LinkOutcomes({required this.child});

  final Widget child;

  @override
  ConsumerState<_LinkOutcomes> createState() => _LinkOutcomesState();
}

class _LinkOutcomesState extends ConsumerState<_LinkOutcomes> {
  @override
  void initState() {
    super.initState();
    // A link that finished while this page was away is already on its row.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final open = ref.read(openLinkModalProvider);
      for (final service in LinkService.values) {
        if (service != open && ref.read(service.status) is LinkDone) {
          ref.read(service.status.notifier).close();
        }
      }
    });
    _showAfterFrame(
      (status) => status is LinkFinishing || status is LinkFailed,
    );
  }

  void _showAfterFrame(bool Function(LinkStatus status) wants) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final service in LinkService.values) {
        if (wants(ref.read(service.status))) {
          unawaited(showLinkModal(context, service));
          return;
        }
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    for (final service in LinkService.values) {
      ref.listen(service.status, (previous, next) {
        if (ref.read(openLinkModalProvider) == service) return;
        if (next is LinkFinishing || next is LinkFailed) {
          unawaited(showLinkModal(context, service));
        } else if (next is LinkDone) {
          // Its dialog was closed while finishing; the row shows the account.
          ref.read(service.status.notifier).close();
        }
      });
    }
    // Another service's answer may have waited behind the dialog just closed.
    ref.listen(openLinkModalProvider, (_, open) {
      if (open == null) _showAfterFrame((status) => status is LinkFailed);
    });
    return widget.child;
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
