// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// The first card after a copy: what the owner needs to open the doors.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../auth/widgets/new_device_banner_host.dart' show signInWhen;
import '../../host/providers/host.dart';
import '../../settings/providers/display_preferences.dart';
import '../../settings/widgets/settings_detail_row.dart';
import '../../settings/widgets/settings_section_header.dart';
import '../providers/move_step.dart';

class MoveServerReady extends ConsumerWidget {
  const MoveServerReady(this.way, {super.key});

  final MoveWay way;

  @override
  Widget build(BuildContext context, WidgetRef ref) => SettingsSectionCard(
    topGap: AppSpacing.s16,
    children: [
      SettingsDetailRow(
        icon: AppIcons.hash,
        title: 'Look around first',
        detail: 'Check the channels and say hello.',
        trailing: AppButton(
          label: 'Open the Space',
          size: AppButtonSize.sm,
          onPressed: () => context.go(Routes.channels),
        ),
        stackTrailingWhenNarrow: true,
        stackBelowWidth: 340,
      ),
      SettingsDetailRow(
        icon: AppIcons.invite,
        title: 'Then invite your people',
        detail: 'A ready message with a link to the apps and the browser.',
        trailing: AppButton(
          label: 'Tell your group',
          variant: AppButtonVariant.primary,
          size: AppButtonSize.sm,
          onPressed: () => ref.read(moveTellingProvider.notifier).state = true,
        ),
        stackTrailingWhenNarrow: true,
        stackBelowWidth: 340,
      ),
      ...switch (way) {
        MoveWay.host => [
          // Only the host knows, and an old copy is no news of theirs any more.
          if (ref.watch(hostProvider).valueOrNull?.move case final move?)
            _BotLeft(move.leftAt),
        ],
        // The report below says what to do with the token or the export.
        MoveWay.ownBot || MoveWay.slack => const [],
      },
    ],
  );
}

class _BotLeft extends ConsumerWidget {
  const _BotLeft(this.at);

  /// Null while it is still there.
  final int? at;

  @override
  Widget build(BuildContext context, WidgetRef ref) => switch (at) {
    null => const SettingsDetailRow(
      icon: AppIcons.clock,
      title: 'Our bot is leaving your Discord server.',
    ),
    final at => SettingsDetailRow(
      icon: AppIcons.allPassed,
      title:
          'Our bot left your Discord server '
          '${signInWhen(at, use24Hour: watchUse24Hour(ref, context))}.',
    ),
  };
}
