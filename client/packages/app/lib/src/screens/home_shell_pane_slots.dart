// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:slimm_design_system/design_system.dart';
import '../features/channels/providers/channel_by_id_provider.dart';
import '../features/channels/providers/threads.dart';
import '../routing/breakpoints.dart';
import '../routing/routes.dart';
import '../widgets/app_panel_reveal.dart';
import '../features/members/widgets/member_pane.dart';
import '../features/messages/screens/thread_screen.dart';
import '../features/video/widgets/docked_video_panel.dart';

// The docked third-pane slots (member roster, thread, video), split from home_shell.dart for the line budget.
/// Builds [build] with whether [channelId] is a DM, resolved from the local store.
Widget withChannelKind(
  WidgetRef ref,
  String channelId,
  Widget Function(bool isDm) build,
) => build(ref.watch(channelIsDmProvider(channelId)));

/// The wide-layout member pane's slot: width-animated, and withheld for a
/// DM regardless of [requested] (the header toggle's own answer, already
/// `memberPaneVisibleProvider`-gated) - that provider defaults open, so
/// hiding only the toggle would still leave the deployment roster showing
/// by default for a two-person conversation, the exact bug `ChannelHeader.isDm`
/// exists to name. [channelId] null (nothing selected) or a store not yet
/// resolved both read as "show": only a confirmed DM withholds it.
class MemberPaneSlot extends ConsumerWidget {
  const MemberPaneSlot({
    super.key,
    required this.channelId,
    required this.requested,
  });

  final String? channelId;

  final bool requested;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = channelId;
    final isDm = requested && id != null && ref.watch(channelIsDmProvider(id));
    return _animated(context, ref, requested && !isDm);
  }

  // Snapped, not tweened: a width tween relays the whole main pane, a live call included, on every frame.
  Widget _animated(BuildContext context, WidgetRef ref, bool show) => ClipRect(
    child: SizedBox(
      width: show ? AppMemberPane.width : 0,
      child: show
          ? OverflowBox(
              minWidth: AppMemberPane.width,
              maxWidth: AppMemberPane.width,
              alignment: Alignment.centerLeft,
              child: AppPanelReveal(
                fromLeft: false,
                child: AppMemberPane(channelId: channelId),
              ),
            )
          : const SizedBox.shrink(),
    ),
  );
}

/// The docked thread, beside the transcript at expanded widths (UX1). Mirrors
/// [MemberPaneSlot]'s reveal exactly - a snapped width that unmounts its
/// content when closed so a hidden pane stops fetching - but wraps
/// [ThreadScreen], whose close affordance clears [dockedThreadsProvider] rather
/// than popping, since docked there is no route entry to pop.
class ThreadPaneSlot extends ConsumerWidget {
  const ThreadPaneSlot({
    super.key,
    required this.channelId,
    required this.besideChannelId,
    required this.requested,
  });

  final String? channelId;

  /// The channel the thread is docked beside, whose entry its close clears.
  final String? besideChannelId;
  final bool requested;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    final id = channelId;
    final show = requested && id != null;
    return ClipRect(
      child: SizedBox(
        width: show ? kThreadPaneWidth : 0,
        child: show
            ? OverflowBox(
                minWidth: kThreadPaneWidth,
                maxWidth: kThreadPaneWidth,
                alignment: Alignment.centerLeft,
                // Container, not DecoratedBox: only Container insets its child by the border, which an opaque Scaffold would otherwise paint over.
                child: Container(
                  decoration: BoxDecoration(
                    // Strong, not subtle: the pane's fill is only a step off the chat's, so the edge carries the division.
                    border: Border(
                      left: BorderSide(color: tokens.borderStrong),
                    ),
                  ),
                  child: AppPanelReveal(
                    fromLeft: false,
                    child: ThreadScreen(
                      channelId: id,
                      onClose: () => closeDockedThread(
                        ref.read(dockedThreadsProvider.notifier),
                        besideChannelId,
                      ),
                    ),
                  ),
                ),
              )
            : const SizedBox.shrink(),
      ),
    );
  }
}

/// The docked video beside the transcript, in the third-pane slot: the
/// player on top and, when the roster would have shown, the roster under it,
/// so a video never costs the reader their member list.
class VideoPaneSlot extends StatelessWidget {
  const VideoPaneSlot({
    super.key,
    required this.channelId,
    required this.withMembers,
  });

  final String? channelId;
  final bool withMembers;

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<AppTokens>()!;
    return SizedBox(
      width: kThreadPaneWidth,
      // Container, not DecoratedBox, for the same inset reason as ThreadPaneSlot.
      child: Container(
        decoration: BoxDecoration(
          border: Border(left: BorderSide(color: tokens.borderStrong)),
        ),
        child: AppPanelReveal(
          fromLeft: false,
          child: DockedVideoPanel(
            layout: DockedVideoLayout.side,
            below: withMembers ? AppMemberPane(channelId: channelId) : null,
          ),
        ),
      ),
    );
  }
}

/// The docked video above the conversation, where no third pane fits. The
/// conversation is its own semantics container, since the modal barrier in
/// its navigator drops everything painted before it in the same one.
Widget videoStripAbove(Widget conversation, {required bool show}) => show
    ? Column(
        children: [
          const DockedVideoPanel(layout: DockedVideoLayout.strip),
          Expanded(child: Semantics(container: true, child: conversation)),
        ],
      )
    : conversation;

/// Which channel the last build drew, and whether the thread pane fitted in it.
final _lastPaneFitProvider = Provider((ref) => _PaneFit());

class _PaneFit {
  String? channelId;
  bool fitted = false;
}

/// Opens a thread that came from its page as a page again when the window
/// narrows under the pane showing it. In any other case (another channel since,
/// or something on top of the shell) it only stops being owed a page.
void repageThreadWithoutRoom(
  BuildContext context,
  WidgetRef ref, {
  required String? threadId,
  required bool fits,
  required String? besideChannelId,
}) {
  final last = ref.read(_lastPaneFitProvider);
  final narrowedHere = last.fitted && last.channelId == besideChannelId;
  last
    ..channelId = besideChannelId
    ..fitted = fits;
  if (fits || threadId == null) return;
  if (!ref.watch(threadsFromPageProvider).contains(threadId)) return;
  final repage = narrowedHere && (ModalRoute.of(context)?.isCurrent ?? true);
  final container = ProviderScope.containerOf(context, listen: false);
  final router = GoRouter.of(context);
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final pages = container.read(threadsFromPageProvider.notifier);
    if (!pages.state.contains(threadId)) return;
    pages.state = {...pages.state}..remove(threadId);
    if (!repage) return;
    closeDockedThread(
      container.read(dockedThreadsProvider.notifier),
      besideChannelId,
    );
    unawaited(router.push(Routes.thread(threadId)));
  });
}
