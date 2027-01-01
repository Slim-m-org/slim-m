// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The invites somebody may see, `GET /invites`: a link just made on top, then
/// the ones still in force, then the past ones folded away.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../../invite_link.dart';
import '../../../../providers/admin_providers.dart';
import '../../../../providers/providers.dart';
import '../../../../routing/routes.dart';
import '../../../../routing/space_panes.dart';
import '../../../members/widgets/invite_friend.dart' show watchCanInviteFriend;
import '../../providers/new_invite.dart';
import '../../providers/space_settings_access.dart';
import '../../widgets/settings_disclosure.dart';
import '../../widgets/settings_empty.dart';
import '../../widgets/settings_link_row.dart';
import '../../widgets/settings_section_header.dart';
import '../settings_screen_scaffold.dart';
import 'invite_row.dart';
import 'paged_load_more_row.dart';

/// For a member the Space lets invite, who has no Space settings to find them
/// in. Whoever has goes on to the Invites tab, there or once their rights load.
class InvitesScreen extends ConsumerWidget {
  const InvitesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(myPermissionsProvider.select(spaceSettingsReachable), (
      _,
      isReachable,
    ) {
      // With a question open on top, `replace` would replace that instead.
      final isOnTop = ModalRoute.of(context)?.isCurrent ?? true;
      if (isReachable && isOnTop) openSpacePane(context, SpacePane.invites);
    });
    return const SettingsScreenScaffold(
      title: 'Invites',
      backTooltip: 'Back to channels',
      backFallback: Routes.channels,
      child: InvitesPane(),
    );
  }
}

class InvitesPane extends ConsumerWidget {
  const InvitesPane({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final made = ref.watch(newInviteProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (made != null) _NewInvite(made),
        // The server lists a member only the invites they made, so they can revoke a leaked link.
        if (watchCanInviteFriend(ref)) const _InviteList(),
      ],
    );
  }
}

/// The link to hand out now, whole, so it can also be read or selected.
class _NewInvite extends ConsumerWidget {
  const _NewInvite(this.invite);

  final api.Invite invite;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final link = buildInviteLink(
      server: ref.watch(serverUrlProvider),
      code: invite.code,
    );
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.s16),
      child: AppCallout(
        tone: AppCalloutTone.accent,
        icon: AppIcons.invite,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: AppSpacing.s8,
          children: [
            Semantics(
              liveRegion: true,
              child: Text(
                'Your new invite',
                style: AppText.caption.copyWith(color: tokens.textPrimary),
              ),
            ),
            SelectableText(
              link,
              style: AppText.code.copyWith(color: tokens.textPrimary),
            ),
            Wrap(
              spacing: AppSpacing.s8,
              runSpacing: AppSpacing.s8,
              children: [
                AppButton(
                  label: 'Copy link',
                  icon: AppIcons.link,
                  variant: AppButtonVariant.primary,
                  size: AppButtonSize.sm,
                  onPressed: () => copyInviteLink(ref, invite.code),
                ),
                AppButton(
                  label: 'Copy code',
                  icon: AppIcons.copy,
                  size: AppButtonSize.sm,
                  onPressed: () => copyInviteCode(ref, invite.code),
                ),
                AppButton(
                  label: 'Done',
                  size: AppButtonSize.sm,
                  onPressed: () =>
                      ref.read(newInviteProvider.notifier).state = null,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Every invite, the ones still in force first and the used, expired and revoked ones apart.
class _InviteList extends ConsumerWidget {
  const _InviteList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final invites = ref.watch(invitesProvider);
    return AppAsyncView<InviteList>(
      value: AppAsyncState(data: invites.valueOrNull, error: invites.error),
      fromTop: kSettingsFirstCardGap,
      errorMessage: 'Could not load invites.',
      onRetry: () => ref.invalidate(invitesProvider),
      data: (context, page) {
        final active = [
          for (final invite in page.items)
            if (invite.usable) invite,
        ];
        final past = [
          for (final invite in page.items)
            if (!invite.usable) invite,
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsSectionCard(
              topGap: kSettingsFirstCardGap,
              children: [
                if (active.isEmpty)
                  const SettingsEmptyState(
                    icon: AppIcons.invite,
                    title: 'No active invites',
                    detail:
                        'Invites you create are listed here, to copy or revoke.',
                  )
                else
                  for (final invite in active)
                    InviteRow(key: ValueKey(invite.code), invite: invite),
              ],
            ),
            if (past.isNotEmpty)
              SettingsSectionCard(
                topGap: kSettingsFirstCardGap,
                children: [
                  SettingsDisclosure(
                    title: _pastTitle,
                    summary: '${past.length}${page.hasMore ? '+' : ''}',
                    searchLabels: const {_pastTitle},
                    children: [
                      for (final invite in past)
                        InviteRow(key: ValueKey(invite.code), invite: invite),
                    ],
                  ),
                ],
              ),
            if (page.hasMore || page.moreFailed)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.s8),
                child: PagedLoadMoreRow(
                  loading: false,
                  error: page.moreFailed
                      ? 'Could not load more invites.'
                      : null,
                  onTap: ref.read(invitesProvider.notifier).loadMore,
                ),
              ),
          ],
        );
      },
    );
  }

  static const _pastTitle = 'Past invites';
}
