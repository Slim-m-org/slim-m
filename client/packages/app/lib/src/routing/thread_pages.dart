// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// How `/thread/:id` is shown: docked beside its parent channel where the
/// window has room for the pane, a page of its own otherwise.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart'
    show AppSpinner, AppSpinnerSize;

import '../features/channels/providers/threads.dart';
import '../features/messages/screens/thread_screen.dart';
import 'breakpoints.dart';
import 'modal_page.dart';
import 'routes.dart';

/// A thread as a page of its own, with the theme's picture behind it as in the
/// chat it came from.
Page<void> threadModalPage(BuildContext context, String threadId) =>
    modalPage(context, ThreadScreen(channelId: threadId), showsPicture: true);

Page<void> threadPage(BuildContext context, GoRouterState state) {
  final threadId = state.pathParameters['channelId']!;
  final width = MediaQuery.sizeOf(context).width;
  // A cold-opened thread - deep link, reload, notification - docks beside its parent at widths that fit the pane, the same as an in-app open (UX1); below that it stays the modal.
  if (LayoutClass.fromWidth(width).fitsThreadPane(width)) {
    return NoTransitionPage<void>(
      child: _ThreadDockRedirect(threadId: threadId),
    );
  }
  return threadModalPage(context, threadId);
}

/// The wide-width landing for a cold-opened `/thread/:id`: resolve its parent
/// channel, then hand off to the shell with the thread docked rather than
/// showing the modal (UX1). A spinner covers the one-frame resolve; if the
/// parent cannot be resolved (offline, or a thread whose parent is gone) it
/// falls back to the thread on its own, exactly what the modal route showed.
class _ThreadDockRedirect extends ConsumerWidget {
  const _ThreadDockRedirect({required this.threadId});

  final String threadId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ref
        .watch(threadParentProvider(threadId))
        .when(
          skipError: true,
          loading: () => const _RedirectSpinner(),
          error: (_, _) => ThreadScreen(channelId: threadId),
          data: (parent) {
            final parentChannelId = parent.parentChannelId;
            if (parentChannelId == null) {
              return ThreadScreen(channelId: threadId);
            }
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!context.mounted) return;
              final container = ProviderScope.containerOf(
                context,
                listen: false,
              );
              // Replaces the thread's entry, or browser back lands on it and this redirect pushes forward again.
              Router.neglect(
                context,
                () => context.go(Routes.channel(parentChannelId)),
              );
              // Docked a frame after landing: mounted mid-navigation, the web composer focused an input the outgoing page owned and dropped every keystroke.
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => dockThread(
                  container,
                  threadId,
                  besideChannelId: parentChannelId,
                  fromPage: true,
                ),
              );
            });
            return const _RedirectSpinner();
          },
        );
  }
}

class _RedirectSpinner extends StatelessWidget {
  const _RedirectSpinner();

  @override
  Widget build(BuildContext context) => const Scaffold(
    body: Center(child: AppSpinner(size: AppSpinnerSize.lg)),
  );
}
