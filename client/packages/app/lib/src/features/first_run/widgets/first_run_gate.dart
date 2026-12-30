// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// Puts first-run setup above the shell while it is owed.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart' show AppFadeIn;

import '../../../routing/routes.dart';
import '../../channels/widgets/channel_rail.dart' show selectedChannelId;
import '../providers/first_run_controller.dart';
import 'first_run_flow.dart';
import 'old_messages_page.dart';

/// What a screen reader calls the setup while it covers the shell.
const firstRunDialogLabel = 'Account setup';

/// Also takes a new member from the empty home into the conversation, once.
class FirstRunGate extends ConsumerWidget {
  const FirstRunGate({required this.child, super.key});

  final Widget child;

  void _land(BuildContext context, WidgetRef ref, String channelId) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted || !ref.read(firstRunControllerProvider).landing) {
          return;
        }
        ref.read(firstRunControllerProvider.notifier).landed();
        final atHome =
            selectedChannelId(context) == null &&
            (ModalRoute.of(context)?.isCurrent ?? true);
        if (atHome) context.go(Routes.channel(channelId));
      });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(firstRunControllerProvider);
    if (state.landing) {
      final channel = ref.watch(firstRunLandingProvider).valueOrNull;
      if (channel != null) _land(context, ref, channel.id);
    }
    return Stack(
      children: [
        // The shell stays mounted so sync carries on; nothing under the setup takes focus, taps or a screen reader.
        Positioned.fill(
          child: ExcludeSemantics(
            excluding: state.active,
            child: ExcludeFocus(
              excluding: state.active,
              child: IgnorePointer(ignoring: state.active, child: child),
            ),
          ),
        ),
        if (state.active)
          Positioned.fill(
            child: Semantics(
              scopesRoute: true,
              namesRoute: true,
              explicitChildNodes: true,
              label: state.oldMessages ? oldMessagesTitle : firstRunDialogLabel,
              child: AppFadeIn(
                offset: 0,
                child: state.oldMessages
                    ? const OldMessagesPage()
                    : const FirstRunFlow(),
              ),
            ),
          ),
      ],
    );
  }
}
