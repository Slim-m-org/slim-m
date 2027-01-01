// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What is being shared right now (decision 0044). The switches are on the
/// Connections pane; this card is on Profile because it shows what your
/// profile card and member row say about you, and only where there is a source.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../providers/activity_feeds.dart';
import '../../../spotify/spotify_link.dart';
import '../../../spotify/spotify_link_status.dart';
import '../../settings/providers/linked_accounts.dart';
import 'activity_card.dart';
import '../../settings/widgets/settings_section_header.dart';

class ActivitySharingSection extends ConsumerWidget {
  const ActivitySharingSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spotifyLinked =
        ref.watch(spotifyLinkStatusProvider) is SpotifyConnected;
    final feeds = [
      for (final feed in ref.watch(availableActivityFeedsProvider))
        if (feed.enabled != shareSpotifyProvider || spotifyLinked) feed,
    ];
    final steam = ref
        .watch(myLinkedAccountsProvider)
        .valueOrNull
        ?.where((link) => link.isSteam)
        .firstOrNull;
    if (feeds.isEmpty && steam == null) return const SizedBox.shrink();
    return const SettingsSectionCard(
      title: 'Activity',
      description:
          'Shown to people who see your status, never when appearing offline.',
      topGap: kDenseSectionTopGap,
      children: [_SharingNow()],
    );
  }
}

class _SharingNow extends ConsumerWidget {
  const _SharingNow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shared = ref.watch(sharedActivityProvider);
    final via = ref.watch(sharedFeedProvider)?.via;
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final secondary = AppText.caption.copyWith(color: tokens.textSecondary);
    return ColoredBox(
      color: tokens.surfaceBase,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.s16,
          vertical: AppSpacing.s8,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 28),
              child: Row(
                children: [
                  Expanded(child: Text('Sharing right now', style: secondary)),
                  Text(
                    shared == null ? 'Nothing' : 'From $via',
                    style: secondary,
                  ),
                ],
              ),
            ),
            if (shared != null) ...[
              const SizedBox(height: AppSpacing.s8),
              ActivityCard(activities: [shared]),
            ],
          ],
        ),
      ),
    );
  }
}
