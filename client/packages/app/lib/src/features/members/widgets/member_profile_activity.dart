// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The profile card's box for what a member is listening to or playing.
///
/// Absent when there is none, like every other piece of the card. It reads
/// its own provider so the card's parent does not rebuild on a track change.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_api/api.dart' as api;
import 'package:slimm_design_system/design_system.dart';

import '../../../external_link.dart';
import '../../settings/providers/linked_accounts.dart';
import '../providers/presence_activity.dart';
import 'activity_card.dart';
import 'profile_card_actions.dart';

class MemberProfileActivity extends ConsumerWidget {
  const MemberProfileActivity({super.key, required this.userId});

  final String userId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activities = ref.watch(memberActivityProvider(userId));
    // Eased, so the buttons below do not jump from under a pointer when one comes or goes.
    return MaybeAnimatedSize(
      duration: AppMotion.base,
      curve: AppMotion.entrance,
      alignment: Alignment.topCenter,
      child: activities.isEmpty
          ? const SizedBox(width: double.infinity)
          : Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.s16,
                0,
                AppSpacing.s16,
                AppSpacing.s12,
              ),
              child: ActivityCard(
                activities: activities,
                actionFor: (activity) => _play(context, activity, ref),
              ),
            ),
    );
  }

  Widget? _play(
    BuildContext context,
    api.PresenceActivity activity,
    WidgetRef ref,
  ) {
    final appId = activity.steamAppId;
    if (appId == null) return null;
    final name = 'Play ${activity.title} on Steam';
    void play() => unawaited(
      openSteamGame(appId, launcher: ref.read(externalUrlLauncherProvider)),
    );
    // Large text leaves the word no room beside the title.
    if (profileTextIsLarge(context)) {
      return ProfileSquareButton(
        icon: AppIcons.play,
        semanticLabel: name,
        tooltip: 'Play',
        onTap: play,
      );
    }
    return ProfileTouchTarget(
      child: AppButton(
        label: 'Play',
        icon: AppIcons.play,
        size: AppButtonSize.sm,
        semanticLabel: name,
        onPressed: play,
      ),
    );
  }
}
