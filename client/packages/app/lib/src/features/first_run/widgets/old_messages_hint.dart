// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Tells somebody long here, once, that old messages may be theirs.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:slimm_design_system/design_system.dart';

import '../../../widgets/banner_host_layout.dart';
import '../../../widgets/shell_callout.dart';
import '../../move_server/providers/move_server_news.dart';
import '../../move_server/providers/old_places.dart';
import '../providers/first_run_controller.dart';

class OldMessagesHintHost extends ConsumerWidget {
  const OldMessagesHintHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hints = ref.watch(
      firstRunControllerProvider.select((s) => s.hintsOldMessages),
    );
    // News of the copy itself comes first, so the two never stack.
    final places = hints && ref.watch(moveServerNewsProvider) == null
        ? ref.watch(myOldPlacesProvider).valueOrNull ?? const <MyOldPlace>[]
        : const <MyOldPlace>[];
    final owed = places.every((p) => p.standing == OldPlaceStanding.open);
    final controller = ref.read(firstRunControllerProvider.notifier);
    return BannerHostLayout(
      banner: places.isEmpty || !owed
          ? null
          : SafeArea(
              bottom: false,
              child: ShellCallout(
                icon: AppIcons.restoreAccess,
                message:
                    'Some old messages from ${servicesOf(places)} may be '
                    'yours.',
                actionLabel: 'Get them back',
                onAction: () => unawaited(controller.askOldMessages()),
                onDismiss: () => unawaited(controller.answerOldMessages()),
              ),
            ),
      child: child,
    );
  }
}
