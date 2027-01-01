// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells whoever may let people in that somebody waits, above the shell.
library;

import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../routing/routes.dart';
import '../../../routing/space_panes.dart';
import '../../../widgets/banner_host_layout.dart';
import '../../../widgets/shell_callout.dart';
import '../providers/join_requests.dart';

class JoinRequestsBannerHost extends ConsumerWidget {
  const JoinRequestsBannerHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(joinRequestsProvider).valueOrNull;
    final newest = (list?.requests ?? const []).fold(
      0,
      (latest, request) => max(latest, request.since),
    );
    final shows = newest > ref.watch(dismissedJoinRequestProvider);
    final total = list?.total ?? 0;
    return BannerHostLayout(
      banner: !shows
          ? null
          : SafeArea(
              bottom: false,
              child: ShellCallout(
                icon: AppIcons.members,
                message: total == 1
                    ? '${list!.requests.first.displayName} waits to be let in.'
                    : '$total people wait to be let in.',
                actionLabel: 'View',
                onAction: () =>
                    context.push(Routes.spaceSettingsPane(SpacePane.joining)),
                onDismiss: () =>
                    ref.read(dismissedJoinRequestProvider.notifier).state =
                        newest,
              ),
            ),
      child: child,
    );
  }
}
